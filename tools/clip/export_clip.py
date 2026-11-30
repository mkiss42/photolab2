#!/usr/bin/env python3
"""OpenAI's CLIP ViT-B/32 image encoder -> clip-vit-b32-visual.onnx for PhotoLab (MIT licence, OpenAI's
weights through Hugging Face transformers). ONNX opset 13, so onnxruntime 1.8.1 (macOS 10.13) can run it.
Input pixel_values (n, 3, 224, 224), output image_embeds (n, 512).

  python3 export_clip.py OUT.onnx
"""
import sys
import torch
from transformers import CLIPVisionModelWithProjection


class Visual(torch.nn.Module):
    def __init__(self, m):
        super().__init__()
        self.m = m

    def forward(self, pixel_values):
        return self.m(pixel_values=pixel_values).image_embeds


def main():
    out = sys.argv[1]
    m = CLIPVisionModelWithProjection.from_pretrained('openai/clip-vit-base-patch32', attn_implementation='eager').eval()
    kw = dict(input_names=['pixel_values'], output_names=['image_embeds'], opset_version=13,
              dynamic_axes={'pixel_values': {0: 'n'}, 'image_embeds': {0: 'n'}})
    with torch.no_grad():
        try:
            torch.onnx.export(Visual(m), torch.zeros(1, 3, 224, 224), out, dynamo=False, **kw)
        except TypeError:
            torch.onnx.export(Visual(m), torch.zeros(1, 3, 224, 224), out, **kw)
    print('written', out)


if __name__ == '__main__':
    main()
