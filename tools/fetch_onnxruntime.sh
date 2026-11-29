#!/bin/bash
# The face engine's runtime (PLAN.md section 8): onnxruntime from Microsoft's NuGet packages, into
# Vendor/onnxruntime (not in git). x86_64: 1.8.1 (runs on macOS 10.13, proven); arm64: 1.16.3.
# Without it, PhotoLab builds without the face engine (a note in the build log).
set -euo pipefail
cd "$(dirname "$0")/.."
D=Vendor/onnxruntime
if [ -f "$D/x86_64/libonnxruntime.1.8.1.dylib" ] && [ -f "$D/arm64/libonnxruntime.1.16.3.dylib" ] && [ -f "$D/include/onnxruntime_c_api.h" ]; then
  echo "onnxruntime: already here"; exit 0
fi
T="$(mktemp -d)"
get() {   # version arch-pattern dest
  curl -sSLf -o "$T/ort-$1.nupkg" "https://www.nuget.org/api/v2/package/Microsoft.ML.OnnxRuntime/$1"
  mkdir -p "$T/pkg-$1" && unzip -q -o "$T/ort-$1.nupkg" -d "$T/pkg-$1"
  L=$(find "$T/pkg-$1/runtimes" -path "*osx*$2*" -name 'libonnxruntime*.dylib' | head -n 1)
  [ -n "$L" ] || { echo "onnxruntime: no $2 library in $1"; exit 1; }
  N="$(basename "$(otool -D "$L" | tail -n 1)")"
  mkdir -p "$D/$3"
  cp "$L" "$D/$3/$N"
  ln -sf "$N" "$D/$3/libonnxruntime.dylib"
  echo "onnxruntime $1 $3: $N"
}
rm -rf "$D"; mkdir -p "$D/include"
get 1.8.1 x64 x86_64
cp "$T"/pkg-1.8.1/build/native/include/*.h "$D/include/"
get 1.16.3 arm64 arm64
cp "$T/pkg-1.8.1/LICENSE.txt" "$D/LICENSE.txt" 2>/dev/null || cp "$(find "$T/pkg-1.8.1" -iname 'LICENSE*' | head -n 1)" "$D/LICENSE.txt"
rm -rf "$T"
