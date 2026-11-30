#!/usr/bin/env python3
"""The face tool's face attributes (if_compact.py / ft_compact.py steps, OpenCV as it uses), for
one picture, compared with PhotoLab's (`PhotoLab --faceattrs MODELS PICTURE`). Exit 1 if they
disagree beyond small rounding: eyes (aspect ratio), head pose, the bogus-face check, gender, age.

  python3 attributes.py --models DIR --image PIC --meanshape meanshape_68.json --swift swift.json
"""
import argparse, json, math, os, sys
import numpy as np
import cv2
import onnx
import onnxruntime as ort

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', 'facespike'))
import reference  # noqa: E402  (load, detect: the same steps the face tool uses)


def mean_std(path):
    """if_compact.py: mxnet-converted models (Sub + Mul in the first 8 nodes, or bn_data) take raw values."""
    g = onnx.load(path).graph
    sub = mul = False
    for nid, node in enumerate(g.node[:8]):
        if node.name.startswith('Sub') or node.name.startswith('_minus'):
            sub = True
        if node.name.startswith('Mul') or node.name.startswith('_mul'):
            mul = True
        if nid < 3 and node.name == 'bn_data':
            sub = mul = True
    return (0.0, 1.0) if (sub and mul) else (127.5, 128.0)


def crop(img, bbox, size):
    w, h = bbox[2] - bbox[0], bbox[3] - bbox[1]
    cx, cy = (bbox[2] + bbox[0]) / 2, (bbox[3] + bbox[1]) / 2
    s = size / (max(w, h) * 1.5)
    M = np.array([[s, 0, size / 2 - cx * s], [0, s, size / 2 - cy * s]], dtype=np.float64)
    return cv2.warpAffine(img, M, (size, size), borderValue=0.0), M


def run(sess, img, mean, std, size):
    # The picture is RGB here (as the face tool's analyzer gets it), so no channel swap.
    blob = cv2.dnn.blobFromImage(img, 1.0 / std, (size, size), (mean, mean, mean), swapRB=False)
    return sess.run(None, {sess.get_inputs()[0].name: blob})[0][0]


def landmarks(sess, ms, img, bbox):
    aimg, M = crop(img, bbox, 192)
    pred = run(sess, aimg, ms[0], ms[1], 192).reshape((-1, 3))[-68:].astype(np.float64)
    pred[:, 0:2] += 1
    pred[:, 0:2] *= 96
    pred[:, 2] *= 96
    IM = cv2.invertAffineTransform(M)
    scale = math.sqrt(IM[0][0] ** 2 + IM[0][1] ** 2)
    out = np.zeros_like(pred)
    for i, p in enumerate(pred):
        out[i, 0:2] = IM @ np.array([p[0], p[1], 1.0])
        out[i, 2] = p[2] * scale
    return out


def ear3d(e):
    return (np.linalg.norm(e[1] - e[5]) + np.linalg.norm(e[2] - e[4])) / (2.0 * np.linalg.norm(e[0] - e[3]))


def pose(mean, lmk):
    Xh = np.hstack((mean, np.ones([mean.shape[0], 1])))
    P = np.linalg.lstsq(Xh, lmk, rcond=-1)[0].T
    R1, R2 = P[0:1, :3], P[1:2, :3]
    r1, r2 = R1 / np.linalg.norm(R1), R2 / np.linalg.norm(R2)
    R = np.concatenate((r1, r2, np.cross(r1, r2)), 0)
    sy = math.sqrt(R[0, 0] ** 2 + R[1, 0] ** 2)
    if sy >= 1e-6:
        x, y, z = math.atan2(R[2, 1], R[2, 2]), math.atan2(-R[2, 0], sy), math.atan2(R[1, 0], R[0, 0])
    else:
        x, y, z = math.atan2(-R[1, 2], R[1, 1]), math.atan2(-R[2, 0], sy), 0
    return [v * 180 / math.pi for v in (x, y, z)]


def eyes_inside(lmk, kps):
    l3 = np.round(lmk).astype(int)
    e1 = np.delete(np.array(l3[36:42], np.int32), 2, 1).reshape((-1, 1, 2))
    e2 = np.delete(np.array(l3[42:48], np.int32), 2, 1).reshape((-1, 1, 2))
    d1, d2 = max(e1[3][0] - e1[0][0]), max(e2[3][0] - e2[0][0])
    k = kps.astype(int)
    t1 = cv2.pointPolygonTest(e1, (int(k[0][0]), int(k[0][1])), True)
    t2 = cv2.pointPolygonTest(e2, (int(k[1][0]), int(k[1][1])), True)
    d = int(max((d1, d2)) / 3)
    return not (t1 < -d and t2 < -d)


def iou(a, b):
    x1, y1, x2, y2 = max(a[0], b[0]), max(a[1], b[1]), min(a[2], b[2]), min(a[3], b[3])
    i = max(0, x2 - x1) * max(0, y2 - y1)
    u = (a[2] - a[0]) * (a[3] - a[1]) + (b[2] - b[0]) * (b[3] - b[1]) - i
    return i / u if u > 0 else 0


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--models', required=True); ap.add_argument('--image', required=True)
    ap.add_argument('--meanshape', required=True); ap.add_argument('--swift', required=True)
    a = ap.parse_args()
    m = a.models
    det = reference.session(m + '/det_10g.onnx')
    lmk_s = reference.session(m + '/1k3d68.onnx'); lmk_ms = mean_std(m + '/1k3d68.onnx')
    ga_s = reference.session(m + '/genderage.onnx'); ga_ms = mean_std(m + '/genderage.onnx')
    print(f'input mean/std: 1k3d68 {lmk_ms}, genderage {ga_ms}')
    mean = np.array(json.load(open(a.meanshape)), dtype=np.float64)
    img = reference.load(a.image, 1600)
    boxes, scores, kpss = reference.detect(det, img, False)
    ref = []
    for b, s, k in zip(boxes, scores, kpss):
        L = landmarks(lmk_s, lmk_ms, img, b)
        g = run(ga_s, crop(img, b, 96)[0], ga_ms[0], ga_ms[1], 96)
        ref.append({'box': [float(x) for x in b], 'score': float(s), 'eye_left': float(ear3d(L[36:42])),
                    'eye_right': float(ear3d(L[42:48])), 'pose': pose(mean, L), 'eyes_inside': eyes_inside(L, k),
                    'gender': int(np.argmax(g[:2])), 'age': int(np.round(g[2] * 100))})
    sw = json.load(open(a.swift))
    if not sw.get('meanshape'):
        print('Swift side: no mean shape bundled'); sys.exit(1)
    bad = len(sw['faces']) != len(ref)
    print(f'faces: reference {len(ref)}, PhotoLab {len(sw["faces"])}')
    for r in ref:
        f = max(sw['faces'], key=lambda x: iou(r['box'], x['box']), default=None)
        if f is None or iou(r['box'], f['box']) < 0.8:
            print('  no PhotoLab face for', [round(x) for x in r['box']]); bad = True; continue
        de = max(abs(r['eye_left'] - f['eye_left']), abs(r['eye_right'] - f['eye_right']))
        dp = max(abs(x - y) for x, y in zip(r['pose'], f['pose'])) if f['pose'] else 99
        da = abs(r['age'] - f['age'])
        ok = de < 0.03 and dp < 3 and da <= 3 and r['gender'] == f['gender'] and r['eyes_inside'] == f['eyes_inside']
        bad = bad or not ok
        print(f"  {'ok ' if ok else 'BAD'} box {[round(x) for x in r['box']]}: eyes {r['eye_left']:.3f}/{r['eye_right']:.3f} vs "
              f"{f['eye_left']:.3f}/{f['eye_right']:.3f}; pose {[round(x, 1) for x in r['pose']]} vs "
              f"{[round(x, 1) for x in f['pose']]}; age {r['age']} vs {f['age']}; gender {r['gender']} vs {f['gender']}; "
              f"inside {r['eyes_inside']} vs {f['eyes_inside']}")
    print('RESULT', 'DIFFERENT' if bad else 'SAME')
    sys.exit(1 if bad else 0)


if __name__ == '__main__':
    main()
