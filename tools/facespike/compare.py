#!/usr/bin/env python3
"""Compare two face outputs (JSON from reference.py or the Swift facespike): same faces (box
overlap), how close the vectors are (cosine similarity). Exit 1 if they disagree.

  python3 compare.py A.json B.json [--min-sim 0.98]
"""
import json, sys, argparse
import numpy as np


def iou(a, b):
    x1, y1, x2, y2 = max(a[0], b[0]), max(a[1], b[1]), min(a[2], b[2]), min(a[3], b[3])
    i = max(0, x2 - x1) * max(0, y2 - y1)
    u = (a[2] - a[0]) * (a[3] - a[1]) + (b[2] - b[0]) * (b[3] - b[1]) - i
    return i / u if u > 0 else 0


ap = argparse.ArgumentParser()
ap.add_argument('a'); ap.add_argument('b'); ap.add_argument('--min-sim', type=float, default=0.98)
x = ap.parse_args()
A, B = json.load(open(x.a)), json.load(open(x.b))
fa, fb = A['faces'], B['faces']
print(f"{x.a}: {len(fa)} faces   {x.b}: {len(fb)} faces")
bad = len(fa) != len(fb)
sims = []
for f in fa:
    best = max(fb, key=lambda g: iou(f['box'], g['box']), default=None)
    if best is None or iou(f['box'], best['box']) < 0.8:
        print(f"  no match for face at {f['box']}"); bad = True; continue
    s = float(np.dot(np.array(f['vector']), np.array(best['vector'])))
    sims.append(s)
    if s < x.min_sim:
        bad = True
if sims:
    print(f"  vector similarity: min {min(sims):.4f}  mean {np.mean(sims):.4f}  (needed >= {x.min_sim})")
print("RESULT", "DIFFERENT" if bad else "SAME")
sys.exit(1 if bad else 0)
