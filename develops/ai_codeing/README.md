# AI编程相关

## 提示词优化

- 项目编码提示词
  参考 https://github.com/multica-ai/andrej-karpathy-skills/blob/main/README.zh.md

```bash
echo "" >> CLAUDE.md
curl https://raw.githubusercontent.com/forrestchang/andrej-karpathy-skills/main/CLAUDE.md >> CLAUDE.md 
```

- UI 设计
    - https://github.com/google-labs-code/stitch-skills

- 代码分析
    - GitNexus

```bash
npm install -g gitnexus
gitnexus --version
gitnexus setup
gitnexus analyze
gitnexus serve
https://gitnexus.vercel.app/


cd /path/to/repo
gitnexus --version
npm update -g gitnexus@rc
gitnexus clean --force
gitnexus analyze --force --embeddings
```

## 搭建业务人员友好 AI 项目

- codebuddy
- git
- 