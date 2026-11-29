#!/usr/bin/env python3
"""Face engine reference (PLAN.md section 8, P22 spike).

Two pipelines over the same InsightFace buffalo_l models:
  facetool - what the lab's face tool does (OpenCV resize / warpAffine, skimage similarity
             transform), the numbers the Swift engine must reproduce;
  plain    - the same steps written out with numpy only, exactly as the Swift engine does them
             (letterbox with bilinear resize, Umeyama similarity, bilinear affine warp).
Prints JSON: faces with box, score, 5 points and the 512 vector (L2-normalised).

  python3 reference.py --models DIR --image PIC [--pipeline facetool|plain] [--max 1600]
"""
import argparse, json, sys
import numpy as np
import onnxruntime as ort

ARC = np.array([[38.2946, 51.6963], [73.5318, 51.5014], [56.0252, 71.7366],
                [41.5493, 92.3655], [70.7299, 92.2041]], dtype=np.float32)


def session(path):
    return ort.InferenceSession(path, providers=['CPUExecutionProvider'])


# ---------------------------------------------------------------- numpy-only pieces (= Swift)

def bilinear_resize(img, w, h):
    """img HxWx3 uint8 -> hxwx3 float32, half-pixel centres (OpenCV INTER_LINEAR)."""
    H, W = img.shape[:2]
    sx, sy = W / w, H / h
    xs = (np.arange(w) + 0.5) * sx - 0.5
    ys = (np.arange(h) + 0.5) * sy - 0.5
    xs = np.clip(xs, 0, W - 1); ys = np.clip(ys, 0, H - 1)
    x0 = np.floor(xs).astype(int); y0 = np.floor(ys).astype(int)
    x1 = np.minimum(x0 + 1, W - 1); y1 = np.minimum(y0 + 1, H - 1)
    fx = (xs - x0)[None, :, None]; fy = (ys - y0)[:, None, None]
    f = img.astype(np.float32)
    top = f[y0][:, x0] * (1 - fx) + f[y0][:, x1] * fx
    bot = f[y1][:, x0] * (1 - fx) + f[y1][:, x1] * fx
    return top * (1 - fy) + bot * fy


def umeyama(src, dst):
    """Similarity transform (2x3) taking src points to dst (skimage's estimate)."""
    n = src.shape[0]
    ms, md = src.mean(0), dst.mean(0)
    s0, d0 = src - ms, dst - md
    A = d0.T @ s0 / n
    d = np.ones(2)
    if np.linalg.det(A) < 0:
        d[1] = -1
    U, S, Vt = np.linalg.svd(A)
    R = U @ np.diag(d) @ Vt
    var = (s0 ** 2).sum() / n
    scale = (S * d).sum() / var
    t = md - scale * R @ ms
    return np.hstack([scale * R, t[:, None]])


def warp_affine(img, M, size):
    """Bilinear sampling of img through the inverse of M (2x3), outside = 0 (cv2.warpAffine)."""
    A = np.vstack([M, [0, 0, 1]])
    Ai = np.linalg.inv(A)
    yy, xx = np.mgrid[0:size, 0:size].astype(np.float64)
    sx = Ai[0, 0] * xx + Ai[0, 1] * yy + Ai[0, 2]
    sy = Ai[1, 0] * xx + Ai[1, 1] * yy + Ai[1, 2]
    H, W = img.shape[:2]
    x0 = np.floor(sx).astype(int); y0 = np.floor(sy).astype(int)
    fx = (sx - x0)[..., None]; fy = (sy - y0)[..., None]
    f = img.astype(np.float32)

    def px(y, x):
        ok = (x >= 0) & (x < W) & (y >= 0) & (y < H)
        v = np.zeros(x.shape + (3,), np.float32)
        v[ok] = f[y[ok], x[ok]]
        return v
    top = px(y0, x0) * (1 - fx) + px(y0, x0 + 1) * fx
    bot = px(y0 + 1, x0) * (1 - fx) + px(y0 + 1, x0 + 1) * fx
    return top * (1 - fy) + bot * fy


# ---------------------------------------------------------------- the pipeline

def detect(det, img, plain, size=640, thresh=0.5, nms=0.4):
    H, W = img.shape[:2]
    if H / W > 1:
        nh, nw = size, int(size / (H / W))
    else:
        nw, nh = size, int(size * (H / W))
    scale = nh / H
    if plain:
        rs = bilinear_resize(img, nw, nh)
    else:
        import cv2
        rs = cv2.resize(img, (nw, nh)).astype(np.float32)
    canvas = np.zeros((size, size, 3), np.float32)
    canvas[:nh, :nw] = rs if plain else rs
    if not plain:
        canvas = np.round(canvas)          # cv2 keeps uint8
    blob = ((canvas - 127.5) / 128.0).transpose(2, 0, 1)[None].astype(np.float32)   # RGB
    outs = det.run(None, {det.get_inputs()[0].name: blob})
    boxes, scores, kpss = [], [], []
    for i, s in enumerate([8, 16, 32]):
        sc = outs[i].reshape(-1)
        bb = outs[i + 3].reshape(-1, 4) * s
        kp = outs[i + 6].reshape(-1, 10) * s
        h, w = size // s, size // s
        cy, cx = np.mgrid[:h, :w]
        centres = np.stack([cx, cy], -1).reshape(-1, 2).astype(np.float32) * s
        centres = np.repeat(centres, 2, axis=0)
        keep = np.where(sc >= thresh)[0]
        c = centres[keep]
        b = np.stack([c[:, 0] - bb[keep, 0], c[:, 1] - bb[keep, 1], c[:, 0] + bb[keep, 2], c[:, 1] + bb[keep, 3]], -1)
        k = np.stack([c[:, j % 2] + kp[keep, j] for j in range(10)], -1).reshape(-1, 5, 2)
        boxes.append(b); scores.append(sc[keep]); kpss.append(k)
    boxes = np.vstack(boxes) / scale; scores = np.concatenate(scores); kpss = np.vstack(kpss) / scale
    order = scores.argsort()[::-1]
    keep = []
    while order.size:
        i = order[0]; keep.append(i)
        xx1 = np.maximum(boxes[i, 0], boxes[order[1:], 0]); yy1 = np.maximum(boxes[i, 1], boxes[order[1:], 1])
        xx2 = np.minimum(boxes[i, 2], boxes[order[1:], 2]); yy2 = np.minimum(boxes[i, 3], boxes[order[1:], 3])
        inter = np.maximum(0, xx2 - xx1 + 1) * np.maximum(0, yy2 - yy1 + 1)
        area = lambda j: (boxes[j, 2] - boxes[j, 0] + 1) * (boxes[j, 3] - boxes[j, 1] + 1)
        ovr = inter / (area(i) + area(order[1:]) - inter)
        order = order[np.where(ovr <= nms)[0] + 1]
    return boxes[keep], scores[keep], kpss[keep]


def embed(rec, img, kps, plain):
    if plain:
        M = umeyama(kps.astype(np.float64), ARC.astype(np.float64))
        crop = warp_affine(img, M, 112)
    else:
        import cv2
        from skimage import transform as trans
        t = trans.SimilarityTransform(); t.estimate(kps, ARC)
        crop = cv2.warpAffine(img, t.params[0:2, :], (112, 112), borderValue=0.0).astype(np.float32)
    blob = ((crop - 127.5) / 127.5).transpose(2, 0, 1)[None].astype(np.float32)
    v = rec.run(None, {rec.get_inputs()[0].name: blob})[0].reshape(-1)
    return v / np.linalg.norm(v)


def load(path, maxside):
    from PIL import Image
    im = Image.open(path).convert('RGB')
    s = max(im.size)
    if maxside and s > maxside:
        f = maxside / s
        im = im.resize((round(im.size[0] * f), round(im.size[1] * f)), Image.BILINEAR)
    return np.asarray(im)      # RGB uint8


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--models', required=True)
    ap.add_argument('--image', required=True)
    ap.add_argument('--pipeline', default='facetool', choices=['facetool', 'plain'])
    ap.add_argument('--max', type=int, default=1600)
    a = ap.parse_args()
    det = session(a.models + '/det_10g.onnx'); rec = session(a.models + '/w600k_r50.onnx')
    img = load(a.image, a.max)
    plain = a.pipeline == 'plain'
    boxes, scores, kpss = detect(det, img, plain)
    faces = [{'box': [round(float(x), 2) for x in b], 'score': round(float(s), 4),
              'kps': [[round(float(x), 2) for x in p] for p in k],
              'vector': [round(float(x), 6) for x in embed(rec, img, k, plain)]}
             for b, s, k in zip(boxes, scores, kpss)]
    json.dump({'pipeline': a.pipeline, 'size': [int(img.shape[1]), int(img.shape[0])], 'faces': faces}, sys.stdout)


if __name__ == '__main__':
    main()
