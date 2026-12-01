#!/usr/bin/env python3
"""PhotoLab's CLIP text side against Hugging Face's: the same token ids for every phrase (exactly), and
text vectors alike (cosine >= 0.999) through PhotoLab's exported model.

  python3 compare_text.py --model clip-vit-b32-text.onnx --swift swift.json
swift.json: {"phrases": [{"text": ..., "ids": [...77], "vector": [...512]}]}  (PhotoLab --cliptext)
"""
import argparse
import json
import sys
import numpy as np
import onnxruntime as ort
import torch
from transformers import CLIPModel, CLIPTokenizer


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--model', required=True)
    ap.add_argument('--swift', required=True)
    a = ap.parse_args()
    got = json.load(open(a.swift))['phrases']
    tok = CLIPTokenizer.from_pretrained('openai/clip-vit-base-patch32')
    ref = CLIPModel.from_pretrained('openai/clip-vit-base-patch32', attn_implementation='eager').eval()
    sess = ort.InferenceSession(a.model, providers=['CPUExecutionProvider'])
    bad = 0
    for g in got:
        t = g['text']
        hf = tok(t, max_length=77, truncation=True)['input_ids']
        hf = hf + [49407] * (77 - len(hf))       # padded with <|endoftext|>, as PhotoLab does
        ids_ok = hf == g['ids']
        with torch.no_grad():
            r = ref.get_text_features(input_ids=torch.tensor([hf])).numpy()[0]
        r = r / np.linalg.norm(r)
        o = sess.run(None, {'input_ids': np.array([hf], dtype=np.float32)})[0][0]
        o = o / np.linalg.norm(o)
        s = np.array(g['vector'], dtype=np.float32)
        cos_model = float(np.dot(o, r))
        cos_swift = float(np.dot(s, r))
        ok = ids_ok and cos_model >= 0.999 and cos_swift >= 0.999
        bad += 0 if ok else 1
        print(f"{'OK ' if ok else 'BAD'} ids {'same' if ids_ok else 'DIFFER'}  onnx/hf {cos_model:.5f}  photolab/hf {cos_swift:.5f}  {t!r}")
        if not ids_ok:
            print('   hf      ', hf[:20])
            print('   photolab', g['ids'][:20])
    print('PASS' if bad == 0 else f'FAIL {bad}')
    sys.exit(1 if bad else 0)


if __name__ == '__main__':
    main()
