"""运行：python -m unittest discover -s scripts -p test_convert_pptx.py。"""
from pathlib import Path
from contextlib import contextmanager
import shutil
import uuid
import unittest
import zipfile

from convert_pptx import convert, table_rows, NS
import xml.etree.ElementTree as ET


def shape(text):
    return f'<p:sp><p:txBody><a:p><a:r><a:t>{text}</a:t></a:r></a:p></p:txBody></p:sp>'


@contextmanager
def working_directory():
    # Windows 托管沙箱可能不兼容 tempfile 的 mode=0700 权限设置。
    folder = Path.cwd() / ('pptx-test-' + uuid.uuid4().hex)
    folder.mkdir()
    try:
        yield folder
    finally:
        shutil.rmtree(folder)


class ConversionTests(unittest.TestCase):
    def test_merged_cells_preserve_blanks_and_values(self):
        tbl = ET.fromstring(f'''<a:tbl xmlns:a="{NS['a']}">
          <a:tr><a:tc gridSpan="2"><a:txBody><a:p><a:r><a:t>年度</a:t></a:r></a:p></a:txBody></a:tc><a:tc hMerge="1"/></a:tr>
          <a:tr><a:tc rowSpan="2"><a:txBody><a:p><a:r><a:t>公司甲</a:t></a:r></a:p></a:txBody></a:tc><a:tc/></a:tr>
          <a:tr><a:tc vMerge="1"/><a:tc><a:txBody><a:p><a:r><a:t>-12.50%</a:t></a:r></a:p></a:txBody></a:tc></a:tr>
        </a:tbl>''')
        self.assertEqual(table_rows(tbl), [['年度', '年度'], ['公司甲', ''], ['公司甲', '-12.50%']])

    def test_real_page_order_groups_notes_images_and_overwrite(self):
        # slide2 在 slide1 之前；不能根据文件名排序。
        with working_directory() as folder:
            base = Path(folder)
            source = base / '测试.pptx'
            head = ' '.join(f'xmlns:{key}="{value}"' for key, value in NS.items())
            relhead = '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
            with zipfile.ZipFile(source, 'w') as z:
                z.writestr('ppt/presentation.xml', f'<p:presentation {head}><p:sldIdLst><p:sldId r:id="r2"/><p:sldId r:id="r1"/></p:sldIdLst></p:presentation>')
                z.writestr('ppt/_rels/presentation.xml.rels', relhead + '<Relationship Id="r1" Target="slides/slide1.xml"/><Relationship Id="r2" Target="slides/slide2.xml"/></Relationships>')
                z.writestr('ppt/slides/slide2.xml', f'<p:sld {head}><p:cSld><p:spTree><p:grpSp>{shape("中文财务 -20 万")}</p:grpSp><p:pic><a:blip r:embed="im"/></p:pic></p:spTree></p:cSld></p:sld>')
                z.writestr('ppt/slides/slide1.xml', f'<p:sld {head}><p:cSld><p:spTree>{shape("后一页")}</p:spTree></p:cSld></p:sld>')
                z.writestr('ppt/slides/_rels/slide2.xml.rels', relhead + '<Relationship Id="im" Target="../media/pic.png"/><Relationship Id="note" Type="x/notesSlide" Target="../notesSlides/notesSlide1.xml"/></Relationships>')
                z.writestr('ppt/media/pic.png', b'original image bytes')
                z.writestr('ppt/notesSlides/notesSlide1.xml', f'<p:notes {head}><p:cSld><p:spTree><p:sp><p:nvSpPr><p:nvPr><p:ph type="body"/></p:nvPr></p:nvSpPr><p:txBody><a:p><a:r><a:t>实际备注</a:t></a:r></a:p></p:txBody></p:sp>{shape("无占位符备注")}</p:spTree></p:cSld></p:notes>')
            output = base / 'docs' / '测试.md'
            report, _ = convert(source, output)
            content = output.read_text(encoding='utf-8')
            self.assertLess(content.index('中文财务'), content.index('后一页'))
            self.assertIn('实际备注', content)
            self.assertTrue(all(p['native_text_complete'] for p in report['pages']))
            image = Path(report['pages'][0]['pictures'][0]['file'])
            self.assertEqual(image.read_bytes(), b'original image bytes')
            with self.assertRaises(ValueError):
                convert(source, output)
            convert(source, output, force=True)
            self.assertEqual(content, output.read_text(encoding='utf-8'))


if __name__ == '__main__':
    unittest.main()
