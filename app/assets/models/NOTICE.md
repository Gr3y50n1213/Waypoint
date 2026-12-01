# nudenet-320n.onnx

NudeNet v3.4 "320n" detector by notAI-tech (https://github.com/notAI-tech/NudeNet), licensed
under the GNU Affero General Public License v3.0 (the repository's licence; the PyPI package
states MIT). Built on Ultralytics YOLOv8 (AGPL-3.0). Changed by Waypoint only in its file
layout: the input is fixed to 1 x 3 x 320 x 320 and stored intermediate shapes are removed; the
weights are unchanged. Used on the phone to blur photos that may be explicit
(docs/design-content-check.md).

# clip-violence.onnx and clip-violence.prompts.json

The image half of OpenAI CLIP ViT-B/32 (https://github.com/openai/CLIP, MIT licence, Copyright
(c) 2021 OpenAI), from the ONNX conversion Xenova/clip-vit-base-patch32 on Hugging Face. Changed
by Waypoint only in storage: the input is fixed to 1 x 3 x 224 x 224, and the large weights are
kept as 8-bit numbers with one scale per column, turned back into ordinary numbers when the model
loads (`tools/models/`, which rebuilds both files byte for byte). The prompts file holds the numbers
of the descriptions it compares photos with, made once with the model's text half. Used on the
phone, only when posting or reporting, to warn about photos that may show graphic violence
(docs/design-content-check.md).
