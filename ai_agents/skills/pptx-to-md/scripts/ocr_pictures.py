"""对转换报告中的图片执行本地 CPU OCR，独立保存候选稿，不修改提取稿。"""
import argparse
import hashlib
import importlib.metadata
import json
from pathlib import Path
import time


def recognize(report_path, output_dir):
    from rapidocr import EngineType, ModelType, OCRVersion, RapidOCR

    report_path = Path(report_path).resolve()
    report = json.loads(report_path.read_text(encoding="utf-8"))
    output_dir = Path(output_dir).resolve()
    output_dir.mkdir(parents=True, exist_ok=False)
    params = {"Global.text_score": 0.0,
              "EngineConfig.onnxruntime.use_cuda": False,
              "EngineConfig.onnxruntime.use_dml": False,
              "EngineConfig.onnxruntime.intra_op_num_threads": 4}
    for stage in ("Det", "Rec"):
        params.update({f"{stage}.engine_type": EngineType.ONNXRUNTIME,
                       f"{stage}.ocr_version": OCRVersion.PPOCRV6,
                       f"{stage}.model_type": ModelType.MEDIUM,
                       f"{stage}.lang_type": "ch"})
    engine = RapidOCR(params=params)
    import rapidocr
    model_dir = Path(rapidocr.__file__).parent / "models"
    model_hashes = {p.name: hashlib.sha256(p.read_bytes()).hexdigest()
                    for p in model_dir.glob("*.onnx")
                    if p.name in {"PP-OCRv6_det_medium.onnx", "PP-OCRv6_rec_medium.onnx",
                                  "ch_ppocr_mobile_v2.0_cls_mobile.onnx"}}
    records = []
    markdown = ["# 图片 OCR 候选稿", "> 未经原图复核，不作为已确认合同事实。坐标为导出原图像素坐标。"]
    for page in report["pages"]:
        for index, picture in enumerate(page["pictures"], 1):
            image = Path(picture["file"])
            if not image.is_absolute():
                raise ValueError("图片路径须为绝对路径，请用绝对输出路径重新运行转换器。")
            item = {"slide": page["page"], "image_index": index,
                    "image": str(image), "review_status": "待原图复核"}
            started = time.perf_counter()
            try:
                item["sha256"] = hashlib.sha256(image.read_bytes()).hexdigest()
                result = engine(str(image))
                texts = [] if result.txts is None else list(result.txts)
                scores = [] if result.scores is None else list(result.scores)
                boxes = [] if result.boxes is None else result.boxes.tolist()
                if not (len(texts) == len(scores) == len(boxes)):
                    raise ValueError("识别文本、置信度和坐标数量不一致")
                item["lines"] = [{"line_id": f"s{page['page']}-i{index}-l{n}",
                                  "text": text, "score": float(score), "polygon": box}
                                 for n, (text, score, box) in enumerate(zip(texts, scores, boxes), 1)]
                item["status"] = "candidate" if texts else "empty_needs_review"
            except Exception as exc:
                item.update(status="failed", error=str(exc))
            item["seconds"] = time.perf_counter() - started
            records.append(item)
            markdown.append(f"## 第{page['page']}页 图片{index}\n\n原图：{image.as_uri()}\n\n状态：{item['status']}")
            # 原样存放于代码块，避免识别出的 Markdown 改变文档结构。
            for line in item.get("lines", []):
                markdown.append(f"{line['line_id']}（置信度 {line['score']:.4f}）\n\n    "
                                + line["text"].replace("\n", "\n    "))
            (output_dir / "ocr.json").write_text(json.dumps({
                "source_report": str(report_path),
                "report_sha256": hashlib.sha256(report_path.read_bytes()).hexdigest(),
                "rapidocr_version": importlib.metadata.version("rapidocr"),
                "source": report.get("source"), "source_sha256": report.get("source_sha256"),
                "model_sha256": model_hashes,
                "model": "PP-OCRv6 medium", "engine": "ONNX Runtime CPU",
                "records": records}, ensure_ascii=False, indent=2), encoding="utf-8")
    (output_dir / "images.md").write_text("\n\n".join(markdown) + "\n", encoding="utf-8")
    return records


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("report", type=Path)
    parser.add_argument("--output-dir", type=Path, required=True)
    args = parser.parse_args()
    records = recognize(args.report, args.output_dir)
    print(json.dumps({"images": len(records), "failed": sum(r["status"] == "failed" for r in records)}, ensure_ascii=False))
    raise SystemExit(1 if any(r["status"] != "candidate" for r in records) else 0)
