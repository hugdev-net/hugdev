#!/usr/bin/env python3
"""Extract Chinese Wikipedia pages into clean zh-cn Markdown."""

from __future__ import annotations

import argparse
import html
import json
import re
import urllib.parse
import urllib.request
from dataclasses import dataclass
from datetime import date
from pathlib import Path
from typing import Iterable


SKIP_SECTIONS = {
    "参考资料",
    "参考文献",
    "参考书目",
    "外部链接",
    "外部连结",
    "参见",
    "注释",
    "注解",
    "脚注",
    "延伸阅读",
    "引用",
}

NOISE_PATTERNS = [
    r"(?is)<style\b.*?</style>",
    r"(?is)<script\b.*?</script>",
    r"(?is)<!--.*?-->",
    r'(?is)<span\b[^>]*class="[^"]*mw-editsection[^"]*"[^>]*>.*?</span>',
    r'(?is)<sup\b[^>]*class="[^"]*reference[^"]*"[^>]*>.*?</sup>',
    r'(?is)<table\b[^>]*class="[^"]*(?:infobox|navbox|vertical-navbox|metadata|toc|sidebar|nowraplinks|portalbox|wikitable)[^"]*"[^>]*>.*?</table>',
    r'(?is)<div\b[^>]*class="[^"]*(?:navbox|shortdescription|hatnote|sidebar|toc|thumb|portal|authority-control)[^"]*"[^>]*>.*?</div>',
    r"(?is)<figure\b.*?</figure>",
]

BLOCK_RE = re.compile(r"(?is)<(h[2-6]|p|li)\b[^>]*>(.*?)</\1>")
TAG_RE = re.compile(r"(?is)<[^>]+>")


@dataclass(frozen=True)
class Target:
    url: str
    output_path: Path


def fetch_wiki_html_zh_cn(title: str) -> str:
    params = {
        "action": "parse",
        "format": "json",
        "formatversion": "2",
        "prop": "text",
        "page": title,
        "redirects": "1",
        "variant": "zh-cn",
        "disabletoc": "1",
    }
    api = "https://zh.wikipedia.org/w/api.php?" + urllib.parse.urlencode(params)
    req = urllib.request.Request(api, headers={"User-Agent": "Mozilla/5.0"})
    with urllib.request.urlopen(req, timeout=45) as resp:
        payload = json.loads(resp.read().decode("utf-8"))

    if "parse" not in payload or "text" not in payload["parse"]:
        raise RuntimeError(f"Failed to parse page '{title}': {payload}")
    return payload["parse"]["text"]


def clean_html(raw_html: str) -> str:
    cleaned = raw_html
    for pattern in NOISE_PATTERNS:
        cleaned = re.sub(pattern, "", cleaned)
    return cleaned


def html_to_text(fragment: str) -> str:
    text = re.sub(r"(?is)<br\s*/?>", "\n", fragment)
    text = TAG_RE.sub("", text)
    text = html.unescape(text)
    text = text.replace("\xa0", " ")
    text = re.sub(r"[ \t]+", " ", text)
    text = re.sub(r"\n\s+", "\n", text)
    text = re.sub(r"\n{3,}", "\n\n", text)
    return text.strip()


def blocks_to_markdown(cleaned_html: str) -> str:
    blocks: list[tuple[str, str]] = []
    skip_section = False

    for match in BLOCK_RE.finditer(cleaned_html):
        tag = match.group(1).lower()
        text = html_to_text(match.group(2))
        if not text:
            continue

        if tag.startswith("h"):
            heading = re.sub(r"\[\s*编辑\s*\]$", "", text).strip()
            skip_section = heading in SKIP_SECTIONS
            if skip_section:
                continue
            level = max(2, min(6, int(tag[1])))
            blocks.append(("heading", "#" * level + " " + heading))
            continue

        if skip_section:
            continue

        if tag == "p":
            blocks.append(("para", text))
        elif tag == "li":
            blocks.append(("list", f"- {text}"))

    lines: list[str] = []
    prev_kind: str | None = None
    for kind, line in blocks:
        if lines and not (kind == "list" and prev_kind == "list"):
            lines.append("")
        lines.append(line)
        prev_kind = kind

    return re.sub(r"\n{3,}", "\n\n", "\n".join(lines)).strip()


def url_to_title(url: str) -> str:
    parsed = urllib.parse.urlparse(url)
    if parsed.netloc != "zh.wikipedia.org" or "/wiki/" not in parsed.path:
        raise ValueError(f"Unsupported URL (must be zh.wikipedia.org/wiki/...): {url}")
    return urllib.parse.unquote(parsed.path.split("/wiki/", 1)[1])


def safe_filename(text: str) -> str:
    return re.sub(r'[\\/:*?"<>|]+', "_", text).strip(" .")


def render_markdown(title: str, url: str, body: str) -> str:
    today = date.today().isoformat()
    return (
        f"# {title}（维基百科）- 高保真清洗版\n\n"
        f"- 来源 URL: {url}\n"
        f"- 抓取日期: {today}\n"
        "- 处理说明:\n"
        "  - 语言: 强制使用 `zh-cn` 变体（优先输出简体中文）。\n"
        "  - 保留: 词条主体章节与段落结构（按页面 `p/h/li` 块提取）。\n"
        "  - 最小清洗: 移除参考角标、编辑控件、导航类模板等噪声。\n\n"
        "## 正文\n\n"
        f"{body}\n"
    )


def resolve_targets(
    urls: Iterable[str],
    output_dir: Path | None,
    output_path: Path | None,
) -> list[Target]:
    url_list = list(urls)
    if not url_list:
        raise ValueError("At least one --url is required.")

    if output_path and len(url_list) != 1:
        raise ValueError("--output-path supports exactly one --url.")

    if output_path:
        return [Target(url=url_list[0], output_path=output_path)]

    if output_dir is None:
        raise ValueError("Use --output-dir for one or more URLs, or --output-path for a single URL.")

    targets = []
    for url in url_list:
        title = url_to_title(url)
        filename = safe_filename(f"{title}_维基百科_高保真清洗版.md")
        targets.append(Target(url=url, output_path=output_dir / filename))
    return targets


def run(targets: list[Target]) -> None:
    for target in targets:
        title = url_to_title(target.url)
        raw_html = fetch_wiki_html_zh_cn(title)
        cleaned = clean_html(raw_html)
        body = blocks_to_markdown(cleaned)
        md = render_markdown(title=title, url=target.url, body=body)

        target.output_path.parent.mkdir(parents=True, exist_ok=True)
        target.output_path.write_text(md, encoding="utf-8")
        print(f"Saved: {target.output_path} ({target.output_path.stat().st_size} bytes)")


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description="Extract zh.wikipedia pages to zh-cn Markdown with paragraph-preserving structure."
    )
    parser.add_argument(
        "--url",
        nargs="+",
        required=True,
        help="One or more zh.wikipedia.org/wiki/... URLs.",
    )
    parser.add_argument(
        "--output-dir",
        type=Path,
        help="Output directory for generated markdown files.",
    )
    parser.add_argument(
        "--output-path",
        type=Path,
        help="Output path for a single URL.",
    )
    return parser.parse_args()


def main() -> None:
    args = parse_args()
    targets = resolve_targets(
        urls=args.url,
        output_dir=args.output_dir,
        output_path=args.output_path,
    )
    run(targets)


if __name__ == "__main__":
    main()
