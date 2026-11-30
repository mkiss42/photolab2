#!/bin/bash
# PhotoLab P22/P24: InsightFace's mean face (68 points, used for the head pose) as a JSON file the app
# bundles (tools/build.sh). InsightFace's own file, MIT licence; not in the repo (like onnxruntime).
# The pickle is read by tools/faceref/meanshape_json.py, which loads numpy arrays only.
set -e
cd "$(dirname "$0")/.."
OUT=Vendor/insightface
mkdir -p "$OUT"
T=$(mktemp -d)
curl -sSLf -o "$T/meanshape_68.pkl" https://raw.githubusercontent.com/deepinsight/insightface/master/python-package/insightface/data/objects/meanshape_68.pkl
python3 tools/faceref/meanshape_json.py "$T/meanshape_68.pkl" "$OUT/meanshape_68.json"
rm -rf "$T"
