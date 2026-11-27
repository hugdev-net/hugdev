# 中文 CPU OCR 选型记录

核查日期：2026-11-03。依据官方文档，不宣称未经同样本比较的“最强”或“最流行”。

| 方案 | 官方能力与本次判断 | 项目状态 |
| --- | --- | --- |
| RapidOCR + PP-OCRv6 medium + ONNX Runtime | 官方已列出 v6 检测、识别及 medium 路线；优先识别质量，适合先建立中文 CPU 基线 | 已添加依赖，实测记录见项目执行计划 |
| PP-OCRv5 server | 有中文多场景及 CPU 官方资料，保留作为后续对照，不能因版本较早直接认定较差 | 未在同样本比较 |
| PP-StructureV3 | 包含版面、表格和 OCR；官方有 CPU 配置和布局模型性能，复杂结构升级候选 | 尚未本机验证，不宣称已经恢复表格 |
| PaddleOCR-VL | 当前官方硬件矩阵包含 x64 CPU；需另外测试运行时间、内存和生成遗漏，不能因支持 CPU 就推定适合批量合同 | 未部署，不作为默认 |

官方参考（持续变化，升级时重新核对并锁依赖）：

- https://rapidai.github.io/RapidOCRDocs/main/en/model_list/
- https://rapidai.github.io/RapidOCRDocs/main/en/install_usage/rapidocr/usage/
- https://rapidai.github.io/RapidOCRDocs/main/en/install_usage/rapidocr/parameters/
- https://github.com/PaddlePaddle/PaddleOCR/blob/main/docs/version3.x/pipeline_usage/PP-StructureV3.en.md
- https://github.com/PaddlePaddle/PaddleOCR/blob/main/docs/version3.x/pipeline_usage/PaddleOCR-VL.en.md

后续同样本比较应覆盖：清晰正文、低分辨率、旋转、盖章覆盖、手写、表格和混合中英文；记录关键金额/日期/比例的完全匹配、遗漏字段、表格对应正确性、耗时与内存。没有人工标注答案的图片不能给出准确率。模型行置信度不是事实正确概率。
