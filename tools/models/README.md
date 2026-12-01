# The on-device photo check models

How the three files in `app/assets/models/` are made from their published sources. Running
these steps with the versions below gives byte-for-byte the same files (checked 2026-12-01).
The models run only on the phone (`docs/design-content-check.md`); their licences are in
`app/assets/models/NOTICE.md`.

## Sources (downloaded 2026-11-16)

| File | Where it comes from | SHA-256 |
|---|---|---|
| `320n.onnx` | the PyPI package `nudenet` 3.4.2 (`nudenet/320n.onnx`), github.com/notAI-tech/NudeNet | `c15d8273adad2d0a92f014cc69ab2d6c311a06777a55545f2c4eb46f51911f0f` |
| `onnx/vision_model.onnx` | huggingface.co/Xenova/clip-vit-base-patch32 | `fd6e1402a588279d1723c7534d4bcba5bc0b14b47dfab0e46f8c47b8270d7d40` |
| `onnx/text_model_quantized.onnx` | same | `73baab855d406190da9faa498cfedf65f15cf309f4cc7385b7b032e6d08e5c3a` |
| `tokenizer.json` | same | `f7f3b7af117d467b58374797691a6438d3e6b9e9cef800dfd5dced7f697a90cd` |

## Tools

Python 3.13 with `onnx` 1.23.2, `numpy` 2.5.5, `onnxruntime` 1.32.0 and `tokenizers` 0.22.2,
in a virtual environment of their own. They are not needed to build the app.

## Steps

Put the downloaded files in one folder (`<in>`) and run, from this folder:

```
python -I fix_shapes.py <in>/320n.onnx nudenet-320n.onnx 320
python -I fix_shapes.py <in>/vision_model.onnx vision_fixed.onnx 224
python -I shrink_weights.py vision_fixed.onnx clip-violence.onnx
python -I prompts_xenova.py <in> clip-violence.prompts.json
```

`prompts_xenova.py` reads `text_model_quantized.onnx` and `tokenizer.json` from `<in>` and the
descriptions from `prompts.py`.

## Results

| File in `app/assets/models/` | SHA-256 |
|---|---|
| `nudenet-320n.onnx` | `f96c12611516dfc923daefb2aeb66025b7e32edba8304dbb2fd7c0667db93de2` |
| `clip-violence.onnx` | `0a5c5fd5c32dbe5b48e7f07f0542d87caf10e862126fa2d5af6c5f6c5d2f6921` |
| `clip-violence.prompts.json` | `cb33f4e3d3b85b1c45003c8063e485564e02c8b914eac8109ae78106addd42dd` |
