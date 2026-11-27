---
name: export-chatgpt-share
description: 将 ChatGPT 共享链接中的对话原文导出为 Markdown，保留用户消息、ChatGPT 回复及过程消息、对话顺序、代码和表格。适用于 chatgpt.com/share 链接归档。
---

# ChatGPT 共享对话导出

从真实浏览器已加载的共享页面提取原始消息，不让模型重新抄写正文。保存目录和文件名服从用户指定；未指定目录且上下文无法确定时，询问用户，不默认写入 docs 或 skill 目录。

## 首选流程

1. 发现浏览器工具：在 `ALL_TOOLS` 中查找 `chrome_devtools` 的 `list_pages`、`new_page`、`evaluate_script`。复用对应共享链接的标签页，或用 `new_page` 打开链接。不要先用搜索引擎或网页摘要抓取，浏览器路径在实际共享页面上已验证可行。
2. 调用 `evaluate_script`，`pageId` 使用工具实际返回的 ID，`sourcePath` 指向本 skill 的 `scripts/extract-share.js`，`format: "function"`，`filePath` 为本地临时 JSON 的绝对路径，`waitForStableDom: true`。脚本是一个函数表达式；不要用 `eval` 执行页面脚本。工具路径权限可能与本地 shell 不同；已知不共享或遭到 `Access denied ... configured workspace roots` 时直接用下方编排桥接，不反复猜路径。
3. 用本地命令运行：

   ```text
   python <skill>/scripts/save-markdown.py --input <临时JSON绝对路径> --output <用户选择的MD绝对路径>
   ```

   浏览器工具输出文件可与本地命令访问同一文件系统时，正文全程不必返回模型。保存脚本接受纯提取结果、浏览器工具 JSON 封装或其文本封装。只输出路径、消息数量、字符数和 SHA-256。默认拒绝覆盖已有文件；只有用户已授权替换时才加 `--overwrite`。
4. 检查成功摘要：用户、最终回复及过程消息数量；文件写后逐字回读校验成功。最终回复给出文件链接，若有不可原生渲染的组件说明一句即可。

## 原文与选择规则

- 保留消息 `content.parts` 的字符串原文，包括空白、错别字、Markdown、代码块、表格、链接及 ChatGPT 专用标签；仅增加标题、来源、角色标题和分隔线。不擅自清理、润色或把组件重新翻译为 Markdown。
- 采用 `linear_conversation` 的既有顺序，不按时间戳重排。包含非隐藏的用户文本、助手 `final` 和 `commentary` 文本及无 channel 的普通文本。
- 排除系统、工具输出、隐藏的重复片段、空文本，以及 thoughts / reasoning_recap。这里的“过程消息”指用户可见的 commentary，不是隐藏推理。
- ChatGPT 共享页可能虚拟化，只展示后半段 DOM；原始路由数据常包含更早的问答。不要只复制 `document.body.innerText`，也不要把导航、登录提示和“展开”按钮写入正文。
- `<Cite>`、`<Link>`、`<box>` 等专用组件按原文保留，普通 Markdown 阅读器未必能渲染。不要声称获得了共享内容以外的原始附件或隐藏消息。

## 提取原理与失败处理

脚本读取 React Router 的内联 `streamController.enqueue` JSON 字符串，解码索引引用表，定位含 `linear_conversation` 的数据对象；不依赖本次对话的固定数组下标或标题。只处理页面数据，不执行网页提供的代码，也不请求私人会话接口。

- 页面尚未加载：查看简短页面状态并等待一次加载后重试。遇到登录、验证码或失效页面，报告具体阻碍；不要导出登录页充当对话。
- 数据结构变化或出现非文本内容：脚本明确失败。先检查少量字段、类型和消息数量，再做有证据的适配；不要整页打印 HTML、全量脚本或全部对话到上下文。
- 工具不支持 `sourcePath` / `filePath` 或路径受限：用下方编排桥接。若也没有编排能力，先确认替代浏览器的可用 API，再通过其数据写文件能力保存相同结构；必要时分块传输，减少正文进入模型上下文。不要假设另一浏览器 API 与 DevTools 相同。
- 只能 DOM 抓取时，先确认所有消息已加载、展开且完整，再转换；明确说明无法保证原始 Markdown 保真，不把降级结果称为原样导出。用户要求原样且无法满足时，说明阻碍。

## 控制上下文成本

正常路径只需浏览器开页或复用、一次脚本提取、本地保存与校验。优先读取摘要而非正文；调试时仅查看字段名、数量和必要的短片段。临时 JSON 放临时目录，不留在用户文档目录；未经用户要求不生成第二份归档、图片附件或清洗版本。

### 编排桥接（Windows 已验证）

在 `functions.exec` 内执行本地读取和浏览器调用，并把返回结果直接传给文件工具；仅 `text()` 打印摘要。以下是流程示例，替换已知 pageId、路径和发现的实际工具名；本地读取使用正确的 shell 引号，不向 shell 插入对话文本。

```javascript
const source = await tools.exec_command({
  cmd: "Get-Content -Raw -Encoding utf8 '<skill绝对路径>/scripts/extract-share.js'"
});
if (source.exit_code !== 0) throw new Error('读取脚本失败');
const result = await tools.mcp__chrome_devtools__evaluate_script({
  pageId: actualPageId, function: source.output.trim(), format: 'function',
  waitForStableDom: true
});
if (result.isError) throw new Error(JSON.stringify(result));
const block = result.content.find(c => c.type === 'text').text;
const begin = block.indexOf('```json\n');
const end = block.lastIndexOf('\n```');
if (begin < 0 || end < begin) throw new Error('浏览器输出封装变化');
const data = JSON.parse(block.slice(begin + 8, end));
// tmpJsonPath 为允许写入、尚不存在的本地临时 JSON 路径。
// 单行 JSON 保留消息内换行，且不会将正文当作 shell 代码执行。
const write = await tools.apply_patch('*** Begin Patch\n*** Add File: ' + tmpJsonPath
  + '\n+' + JSON.stringify(data) + '\n*** End Patch');
text(write);
text({counts: data.counts, messages: data.messages.length});
```

然后执行保存脚本。`apply_patch` 不可用时可用可靠的文件 API 或固定 Python 程序写入工具结果的 UTF-8 编码数据；不要手工抄写正文。新环境优先检查工具描述，无法确定封装时仅检查响应结构。
