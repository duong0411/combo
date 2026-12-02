#!/usr/bin/env python3
"""
Convert pretrained YOLOv8n Fire & Smoke ONNX (fiacecson20/cctv-ai-fire-smoke) -> NCNN
for SafeGuard Combo mobile app.

Model details:
  - HuggingFace: fiacecson20/cctv-ai-fire-smoke (best.onnx)
  - Input: images [1, 3, 320, 320] (RGB 0..1)
  - Output: output0 [1, 6, 2100] = cx, cy, w, h, score_fire, score_smoke
  - Classes: 0 = fire, 1 = smoke

Outputs:
  mobile/assets/models/fire.param
  mobile/assets/models/fire.bin
  mobile/assets/models/fire_labels.json
"""

from __future__ import annotations

import json
import shutil
import subprocess
import sys
import urllib.request
from pathlib import Path

import onnx
import onnxslim
from onnx import helper, numpy_helper

ROOT = Path(__file__).resolve().parents[1]
WORK = ROOT / "tools" / "_fire_export"
OUT_DIR = ROOT / "mobile" / "assets" / "models"
HF_ONNX_URL = "https://huggingface.co/fiacecson20/cctv-ai-fire-smoke/resolve/main/best.onnx"


def find_onnx2ncnn() -> Path:
    candidates = [
        Path(r"D:\duongpv\face_alot\tools\ncnn_bin\onnx2ncnn.exe"),
        Path(
            r"D:\duongpv\face_alot\tools\ncnn_extract\ncnn-20250916-windows-vs2022-shared\x64\bin\onnx2ncnn.exe"
        ),
        WORK / "ncnn_tools" / "onnx2ncnn.exe",
    ]
    for c in candidates:
        if c.exists():
            return c
    exe = shutil.which("onnx2ncnn")
    if exe:
        return Path(exe)
    raise FileNotFoundError("onnx2ncnn.exe not found")


def convert_opset20_split_to_op12(src_onnx: Path, dst_onnx: Path) -> None:
    """Convert opset-20 Split(x, split_tensor) into opset-12 Split(x) with split attr."""
    model = onnx.load(str(src_onnx))
    inits = {
        init.name: numpy_helper.to_array(init).tolist()
        for init in model.graph.initializer
    }

    for node in model.graph.node:
        if (
            node.op_type == "Split"
            and len(node.input) == 2
            and node.input[1] in inits
        ):
            splits = [int(v) for v in inits[node.input[1]]]
            del node.input[1]
            node.attribute.append(helper.make_attribute("split", splits))

    used_inputs = {inp for n in model.graph.node for inp in n.input}
    kept_inits = [
        init for init in model.graph.initializer if init.name in used_inputs
    ]
    del model.graph.initializer[:]
    model.graph.initializer.extend(kept_inits)
    model.opset_import[0].version = 12

    slimmed = onnxslim.slim(model)
    onnx.save(slimmed, str(dst_onnx))


def main() -> int:
    WORK.mkdir(parents=True, exist_ok=True)
    OUT_DIR.mkdir(parents=True, exist_ok=True)

    raw_onnx = WORK / "fiacecson_best.onnx"
    local_cached = Path(
        r"D:\duongpv\camera_Al_full\fire_smoke_ai\models\fire_smoke.onnx"
    )
    if not raw_onnx.exists():
        if local_cached.exists():
            shutil.copy2(local_cached, raw_onnx)
        else:
            print("Downloading fiacecson20/cctv-ai-fire-smoke best.onnx...")
            urllib.request.urlretrieve(HF_ONNX_URL, raw_onnx)

    op12_onnx = WORK / "fire_fiac_op12.onnx"
    convert_opset20_split_to_op12(raw_onnx, op12_onnx)

    exe = find_onnx2ncnn()
    param_out = OUT_DIR / "fire.param"
    bin_out = OUT_DIR / "fire.bin"
    subprocess.run(
        [str(exe), str(op12_onnx), str(param_out), str(bin_out)],
        cwd=str(exe.parent),
        check=True,
    )

    labels = {
        "source": "fiacecson20/cctv-ai-fire-smoke",
        "url": "https://huggingface.co/fiacecson20/cctv-ai-fire-smoke",
        "task": "detect",
        "input": 320,
        "mean": [0, 0, 0],
        "std": [255, 255, 255],
        "output": "output0 [1, 6, 2100] = cx,cy,w,h + fire,smoke",
        "labels": ["fire", "smoke"],
        "vi": {
            "fire": "Lửa",
            "smoke": "Khói",
        },
        "conf_default": 0.35,
        "nms_iou": 0.45,
    }
    (OUT_DIR / "fire_labels.json").write_text(
        json.dumps(labels, indent=2, ensure_ascii=False),
        encoding="utf-8",
    )

    print("Exported:", param_out, param_out.stat().st_size, "bytes")
    print("Exported:", bin_out, bin_out.stat().st_size, "bytes")
    return 0


if __name__ == "__main__":
    sys.exit(main())
