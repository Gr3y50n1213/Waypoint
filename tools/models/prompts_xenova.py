"""Writes prompts.json for the CLIP B/32 violence check from the text half used to measure it
(clip/text_model_quantized.onnx), so the shipped numbers match the measurement.
Usage: python -I prompts_xenova.py <clip_dir> <out.json>
"""
import json
import os
import sys

import numpy as np
import onnxruntime as ort
from tokenizers import Tokenizer

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from prompts import GRAPHIC, SAFE  # noqa: E402

clip_dir, out = sys.argv[1], sys.argv[2]
tok = Tokenizer.from_file(os.path.join(clip_dir, "tokenizer.json"))
text = ort.InferenceSession(os.path.join(clip_dir, "text_model_quantized.onnx"), providers=["CPUExecutionProvider"])
t = np.array([text.run(None, {"input_ids": np.array([tok.encode(p).ids], dtype=np.int64)})[0][0] for p in GRAPHIC + SAFE])
t /= np.linalg.norm(t, axis=1, keepdims=True)
json.dump({"graphic": len(GRAPHIC), "scale": 100.0, "embeds": [[round(float(x), 6) for x in r] for r in t]}, open(out, "w"))
print("prompts", len(t), "dims", t.shape[1])
