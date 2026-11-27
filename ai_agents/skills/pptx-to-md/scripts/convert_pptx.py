"""PPTX 到 Markdown 的确定性提取；图片语义转写由调用方完成。"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import posixpath
import re
import sys
from urllib.parse import quote
import xml.etree.ElementTree as ET
import zipfile

NS = {
    'a': 'http://schemas.openxmlformats.org/drawingml/2006/main',
    'p': 'http://schemas.openxmlformats.org/presentationml/2006/main',
    'r': 'http://schemas.openxmlformats.org/officeDocument/2006/relationships',
    'c': 'http://schemas.openxmlformats.org/drawingml/2006/chart',
}


def paragraphs(node):
    result = []
    for para in node.findall('.//a:p', NS):
        parts = []
        for el in para.iter():
            if el.tag == f'{{{NS["a"]}}}t':
                parts.append(el.text or '')
            elif el.tag == f'{{{NS["a"]}}}br':
                parts.append('\n')
        result.append(''.join(parts))
    return result


def escape(value):
    return (value.replace('&', '&amp;').replace('<', '&lt;')
            .replace('>', '&gt;').replace('\\', '\\\\').replace('|', '\\|')
            .replace('*', '\\*').replace('_', '\\_').replace('`', '\\`')
            .replace('\n', '<br>'))


def md_table(rows):
    if not rows:
        return ''
    width = max(map(len, rows))
    rows = [row + [''] * (width - len(row)) for row in rows]
    lines = ['| ' + ' | '.join(escape(c) for c in row) + ' |' for row in rows]
    lines.insert(1, '| ' + ' | '.join(['---'] * width) + ' |')
    return '\n'.join(lines)


def table_rows(tbl):
    rows, spans = [], {}
    for ri, tr in enumerate(tbl.findall('a:tr', NS)):
        row = []
        for ci, tc in enumerate(tr.findall('a:tc', NS)):
            value = '\n'.join(paragraphs(tc))
            if tc.get('hMerge') == '1' or tc.get('vMerge') == '1':
                value = spans.get((ri, ci), '')
            else:
                for r in range(ri, ri + int(tc.get('rowSpan', '1'))):
                    for c in range(ci, ci + int(tc.get('gridSpan', '1'))):
                        spans[r, c] = value
            row.append(value)
        rows.append(row)
    return rows


def relationships(z, part):
    relpath = posixpath.join(posixpath.dirname(part), '_rels', posixpath.basename(part) + '.rels')
    if relpath not in z.namelist():
        return {}
    result = {}
    for rel in ET.fromstring(z.read(relpath)):
        target = rel.get('Target', '')
        external = rel.get('TargetMode') == 'External'
        resolved = target if external else posixpath.normpath(
            target.lstrip('/') if target.startswith('/') else
            posixpath.join(posixpath.dirname(part), target))
        result[rel.get('Id')] = {'target': resolved, 'external': external,
                                 'type': rel.get('Type', '').rsplit('/', 1)[-1]}
    return result


def relative_link(path, base):
    return quote(Path(os.path.relpath(path, base)).as_posix(), safe='/')


def convert(source, output, force=False):
    if output.suffix.lower() != '.md' or source.resolve() == output.resolve():
        raise ValueError('输出必须为独立的 .md 文件，不能覆盖源文件。')
    report_path = output.with_suffix('.extraction.json')
    if not force and (output.exists() or report_path.exists()):
        raise ValueError('输出 Markdown 或报告已存在；请另选文件名，或明确使用 --force。')
    if source.suffix.lower() != '.pptx':
        raise ValueError('仅支持 .pptx；旧版 .ppt 需先转存。')
    report = {'source': str(source), 'source_sha256': hashlib.sha256(source.read_bytes()).hexdigest(), 'pages': [], 'warnings': [],
              'review_status': '原生内容自动提取；图片文字、复杂版面及图表尚待核对'}
    asset_dir = output.parent / 'assets' / output.stem
    lines = ['# ' + escape(source.stem),
             '> 来源：[' + escape(source.name) + '](' + relative_link(source, output.parent) + ')。',
             '> 自动提取稿：按实际页序保留原文，不校正数据。合并单元格展开重复原值；空白不代表零。多层表头暂保留为多行。图片内容、图表和视觉阅读顺序需核对。']
    with zipfile.ZipFile(source) as z:
        pres = ET.fromstring(z.read('ppt/presentation.xml'))
        presrels = relationships(z, 'ppt/presentation.xml')
        slides = pres.findall('p:sldIdLst/p:sldId', NS)
        for number, slide_id in enumerate(slides, 1):
            part = presrels[slide_id.get(f'{{{NS["r"]}}}id')]['target']
            root = ET.fromstring(z.read(part))
            rels = relationships(z, part)
            page = {'page': number, 'part': part, 'blocks': [], 'pictures': [],
                    'charts': [], 'warnings': []}
            emitted = []
            lines.append(f'## 第{number}页')
            tree = root.find('p:cSld/p:spTree', NS)
            for node in tree.iter():
                kind = node.tag.rsplit('}', 1)[-1]
                if kind not in ('sp', 'graphicFrame', 'pic'):
                    continue
                position = node.find('.//a:xfrm', NS)
                block = {'type': kind, 'position': ET.tostring(position, encoding='unicode')
                         if position is not None else None}
                if kind == 'sp':
                    values = paragraphs(node)
                    if not any(values):
                        continue
                    block['paragraphs'] = values
                    emitted.extend(values)
                    lines.append('\n\n'.join(escape(v) for v in values if v.strip()))
                elif kind == 'graphicFrame':
                    tables = node.findall('.//a:tbl', NS)
                    charts = node.findall('.//c:chart', NS)
                    for tbl in tables:
                        rows = table_rows(tbl)
                        lines.append(md_table(rows))
                        block['rows'] = rows
                        emitted.extend(p for tc in tbl.findall('.//a:tc', NS) for p in paragraphs(tc))
                    for chart in charts:
                        rel = rels.get(chart.get(f'{{{NS["r"]}}}id'), {})
                        item = {'part': rel.get('target'), 'cached_text': []}
                        if rel and not rel['external']:
                            cr = ET.fromstring(z.read(rel['target']))
                            item['cached_text'] = [el.text for el in cr.iter()
                                                   if el.tag in (f'{{{NS["c"]}}}v', f'{{{NS["a"]}}}t') and el.text]
                        page['charts'].append(item)
                        lines.append('### 图表缓存数据（待核对系列、类别、单位及视觉关系）')
                        lines.append('```json\n' + json.dumps(item, ensure_ascii=False, indent=2) + '\n```')
                    if not tables and not charts:
                        page['warnings'].append('存在未展开的图形对象（可能为 SmartArt、嵌入对象等），需查看原页。')
                        lines.append('> 此处有未展开的图形对象，需查看原页补充。')
                else:
                    for blip in node.findall('.//a:blip', NS):
                        rid = blip.get(f'{{{NS["r"]}}}embed') or blip.get(f'{{{NS["r"]}}}link')
                        rel = rels.get(rid, {})
                        if not rel or rel['external']:
                            page['warnings'].append('存在外链或缺失图片，未下载。')
                            continue
                        target = rel['target']
                        asset_dir.mkdir(parents=True, exist_ok=True)
                        dest = asset_dir / f'slide-{number:03d}-image-{len(page["pictures"])+1:02d}{Path(target).suffix}'
                        dest.write_bytes(z.read(target))
                        item = {'file': str(dest), 'source_part': target, 'review_status': '待查看图片'}
                        page['pictures'].append(item)
                        lines.append(f'![第{number}页图片{len(page["pictures"])}]({relative_link(dest, output.parent)})')
                page['blocks'].append(block)
            original = paragraphs(root)
            page['native_text_complete'] = [v for v in original if v.strip()] == [v for v in emitted if v.strip()]
            if not page['native_text_complete']:
                page['warnings'].append('存在未按常规对象提取的原生文字，以下补存全页原生段落以防遗漏。')
                lines.append('### 原生文字补存（顺序待核对，可能重复）')
                lines.extend(escape(v) for v in original if v.strip())
                page['fallback_paragraphs'] = original
            page['native_paragraph_count'] = sum(bool(v.strip()) for v in original)
            for rel in rels.values():
                if rel['type'] == 'notesSlide' and not rel['external']:
                    notes = ET.fromstring(z.read(rel['target']))
                    values = []
                    for shape in notes.findall('.//p:sp', NS):
                        ph = shape.find('p:nvSpPr/p:nvPr/p:ph', NS)
                        if ph is None or ph.get('type') == 'body':
                            values.extend(paragraphs(shape))
                    values = [v for v in values if v.strip()]
                    if values:
                        page['notes'] = values
                        lines.append('### 演讲者备注')
                        lines.extend(escape(v) for v in values)
            if root.findall('.//p:oleObj', NS):
                page['warnings'].append('存在嵌入对象，未执行或展开。')
            for warning in page['warnings']:
                report['warnings'].append(f'第{number}页：{warning}')
            report['pages'].append(page)
        report['slide_count'] = len(slides)
    output.parent.mkdir(parents=True, exist_ok=True)
    output.write_text('\n\n'.join(lines) + '\n', encoding='utf-8')
    report_path.write_text(json.dumps(report, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
    return report, report_path


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('source', type=Path)
    parser.add_argument('--output', type=Path)
    parser.add_argument('--force', action='store_true', help='覆盖自动提取稿和报告')
    args = parser.parse_args()
    source = args.source.resolve()
    output = (args.output or Path('docs') / (source.stem + '.md')).resolve()
    try:
        report, report_path = convert(source, output, args.force)
    except (OSError, ValueError, KeyError, zipfile.BadZipFile, ET.ParseError) as exc:
        print(f'转换失败：{exc}', file=sys.stderr)
        return 1
    print(json.dumps({'markdown': str(output), 'report': str(report_path),
                      'slides': report['slide_count'],
                      'pictures_to_review': sum(len(p['pictures']) for p in report['pages']),
                      'charts_to_review': sum(len(p['charts']) for p in report['pages']),
                      'warnings': report['warnings']}, ensure_ascii=False, indent=2))
    return 0


if __name__ == '__main__':
    sys.exit(main())
