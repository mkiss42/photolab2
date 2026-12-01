#!/usr/bin/env python3
"""OpenAI's CLIP ViT-B/32 TEXT encoder -> clip-vit-b32-text.onnx, and its BPE merges -> clip-merges.txt,
for PhotoLab's semantic search (P25). MIT licence, OpenAI's weights through Hugging Face transformers.
ONNX opset 13 (onnxruntime 1.8.1, macOS 10.13).

Input input_ids (n, 77) as FLOAT (PhotoLab's onnxruntime door takes float tensors; the model casts them),
padded with 49407 (<|endoftext|>) so the end-of-text position is the first highest id. Output text_embeds (n, 512).

  python3 export_clip_text.py OUT_DIR
"""
import os
import shutil
import sys
import torch
from transformers import CLIPTextModelWithProjection, CLIPTokenizer


class Text(torch.nn.Module):
    def __init__(self, m):
        super().__init__()
        self.m = m

    def forward(self, input_ids):
        return self.m(input_ids=input_ids.long()).text_embeds


def main():
    out = sys.argv[1]
    os.makedirs(out, exist_ok=True)
    name = 'openai/clip-vit-base-patch32'
    m = CLIPTextModelWithProjection.from_pretrained(name, attn_implementation='eager').eval()
    tok = CLIPTokenizer.from_pretrained(name)
    files = tok.save_vocabulary(out)
    merges = [f for f in files if f.endswith('merges.txt')][0]
    shutil.copyfile(merges, os.path.join(out, 'clip-merges.txt'))
    dummy = torch.full((1, 77), 49407.0)
    path = os.path.join(out, 'clip-vit-b32-text.onnx')
    kw = dict(input_names=['input_ids'], output_names=['text_embeds'], opset_version=13,
              dynamic_axes={'input_ids': {0: 'n'}, 'text_embeds': {0: 'n'}})
    with torch.no_grad():
        try:
            torch.onnx.export(Text(m), dummy, path, dynamo=False, **kw)
        except TypeError:
            torch.onnx.export(Text(m), dummy, path, **kw)
    print('written', path, 'and clip-merges.txt')


if __name__ == '__main__':
    main()
