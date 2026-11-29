facespike - PhotoLab face engine test (P22)

Finds faces with InsightFace buffalo_l the way PhotoLab will, in Swift, without Python.
Models are not included: use the face tool's buffalo_l folder (det_10g.onnx, w600k_r50.onnx).

On each test Mac (10.13 Intel, an Intel 11+, Apple Silicon):
  1. Copy this folder to the Mac (keep lib/ next to facespike).
  2. In Terminal, in this folder:
       xattr -dr com.apple.quarantine .
       chmod +x facespike
       ./facespike --version
       ./facespike --models /path/to/buffalo_l --image /path/to/a/picture.jpg > out.txt
  3. Retype from out.txt: the "onnxruntime" version, the number of faces ("box" appears once
     per face) and the three "seconds" values. Don't send out.txt from a lab picture: it holds
     the face vectors of the people in it.

--version alone checks that onnxruntime loads on this Mac.
