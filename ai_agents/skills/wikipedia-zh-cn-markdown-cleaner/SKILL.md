---
name: wikipedia-zh-cn-markdown-cleaner
description: Extract and clean Chinese Wikipedia pages into knowledge-graph-friendly Markdown. Use when the user asks to read one or more zh.wikipedia.org URLs, force Simplified Chinese output (zh-cn), remove navigation/ads-like noise, preserve paragraph structure, and save Markdown files to a target folder.
---

# Wikipedia Zh-CN Markdown Cleaner

Use the bundled script to convert Chinese Wikipedia pages into clean Markdown for RAG or knowledge graph ingestion.

## Run

Use this command for one URL:

```powershell
python "C:\Users\62639\.codex\skills\wikipedia-zh-cn-markdown-cleaner\scripts\wikipedia_zhcn_to_markdown.py" `
  --url "https://zh.wikipedia.org/wiki/%E8%8D%B7%E5%85%B0" `
  --output-dir "D:\works\net263\07-AI知识库\网页抓取信息"
```

Use this command for multiple URLs:

```powershell
python "C:\Users\62639\.codex\skills\wikipedia-zh-cn-markdown-cleaner\scripts\wikipedia_zhcn_to_markdown.py" `
  --url "https://zh.wikipedia.org/wiki/%E6%AF%94%E5%88%A9%E6%97%B6" "https://zh.wikipedia.org/wiki/%E8%8D%B7%E5%85%B0" `
  --output-dir "D:\works\net263\07-AI知识库\网页抓取信息"
```

## Behavior

- Force MediaWiki `zh-cn` variant.
- Keep section headings and paragraph/list block boundaries from page HTML (`h2-h6`, `p`, `li`).
- Remove edit links, reference superscripts, nav/TOC/navbox/infobox noise.
- Skip common reference-style sections (`参考资料`, `参考文献`, `外部链接`, `注释`, `参见`, etc.).
- Save UTF-8 Markdown with source URL and fetch date metadata.

## Output Naming

- Default filename: `<Title>_维基百科_高保真清洗版.md`.
- Replace path-hostile characters with `_`.

## Notes

- If writing outside sandboxed paths, request escalated permission before saving files.
- If the user asks for stronger fidelity, reduce removed HTML blocks in script `NOISE_PATTERNS`.

## Windows Validation

Use the bundled validator wrapper to avoid Windows GBK decode issues:

```powershell
powershell -ExecutionPolicy Bypass -File "C:\Users\62639\.codex\skills\wikipedia-zh-cn-markdown-cleaner\scripts\quick_validate_windows_utf8.ps1"
```