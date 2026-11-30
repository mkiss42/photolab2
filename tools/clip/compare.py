#!/usr/bin/env python3
"""PhotoLab's CLIP numbers (PhotoLab --clipembed MODEL PICTURE) against the reference: the ONNX model
with Hugging Face's own preprocessing (CLIPImageProcessor), and the PyTorch model itself. Exit 1 if
PhotoLab's vector is not alike (cosine similarity under --min).

  python3 compare.py --model clip-vit-b32-visual.onnx --image PIC --swift swift.json [--min 0.98]
"""
import argparse, json, sys
import numpy as np
import onnxruntime as ort
from PIL import Image
from transformers import CLIPImageProcessor


def norm(v):
    v = np.asarray(v, dtype=np.float64).reshape(-1)
    return v / np.linalg.norm(v)


ap = argparse.ArgumentParser()
ap.add_argument('--model', required=True); ap.add_argument('--image', required=True)
ap.add_argument('--swift', required=True); ap.add_argument('--min', type=float, default=0.98)
a = ap.parse_args()
px = CLIPImageProcessor.from_pretrained('openai/clip-vit-base-patch32')(images=Image.open(a.image).convert('RGB'), return_tensors='np')['pixel_values']
s = ort.InferenceSession(a.model, providers=['CPUExecutionProvider'])
ref = norm(s.run(None, {'pixel_values': px.astype(np.float32)})[0])
try:
    import torch
    from transformers import CLIPVisionModelWithProjection
    m = CLIPVisionModelWithProjection.from_pretrained('openai/clip-vit-base-patch32', attn_implementation='eager').eval()
    with torch.no_grad():
        pt = norm(m(pixel_values=torch.from_numpy(px)).image_embeds.numpy())
    print(f'ONNX vs PyTorch: {float(ref @ pt):.5f}')
except Exception as e:
    print('PyTorch check skipped:', e)
sw = json.load(open(a.swift))
sim = float(ref @ norm(sw['vector']))
print(f'PhotoLab ({sw.get("seconds", "?")} s) vs reference: {sim:.5f} (needed >= {a.min})')
print('RESULT', 'SAME' if sim >= a.min else 'DIFFERENT')
sys.exit(0 if sim >= a.min else 1)
