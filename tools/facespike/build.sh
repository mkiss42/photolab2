#!/bin/bash
# Build the face engine spike (PLAN.md P22): a universal command-line program plus onnxruntime.
#   tools/facespike/build.sh ORT_X64_DIR ORT_ARM64_DIR OUT_DIR
# ORT_*_DIR: an unpacked onnxruntime macOS package (include/, lib/). x86_64 is built for 10.13,
# arm64 for 11.0; both use the x86_64 package's (1.8) headers, i.e. API version 8.
set -euo pipefail
X="$1"; A="$2"; OUT="$3"
HERE="$(cd "$(dirname "$0")" && pwd)"
rm -rf "$OUT"; mkdir -p "$OUT/lib" "$OUT/obj"
LIBS=()
for arch in x86_64 arm64; do
  if [ "$arch" = x86_64 ]; then D="$X"; MIN=10.13; else D="$A"; MIN=11.0; fi
  LIB="$(ls "$D"/lib/libonnxruntime*.dylib | grep -v '\.dSYM' | head -n 1)"
  # Named as its install name says (the program finds it by that name next to it in lib/).
  NAME="$(basename "$(otool -D "$LIB" | tail -n 1)")"
  echo "facespike: $arch uses $NAME (built for macOS $MIN)"
  mkdir -p "$OUT/obj/lib-$arch"
  cp "$LIB" "$OUT/obj/lib-$arch/$NAME"
  ln -sf "$NAME" "$OUT/obj/lib-$arch/libonnxruntime.dylib"
  xcrun clang -c "$HERE/../../Vendor/ORTGlue/ort_glue.c" -arch "$arch" -mmacosx-version-min="$MIN" -I "$X/include" -O2 -Wall \
    -o "$OUT/obj/glue-$arch.o"
  xcrun swiftc -O -swift-version 5 -target "$arch-apple-macos$MIN" "$HERE/main.swift" "$OUT/obj/glue-$arch.o" \
    -import-objc-header "$HERE/../../Vendor/ORTGlue/ort_glue.h" -L "$OUT/obj/lib-$arch" -lonnxruntime \
    -Xlinker -rpath -Xlinker @executable_path/lib -o "$OUT/obj/facespike-$arch"
  LIBS+=("$OUT/obj/lib-$arch/$NAME")
done
xcrun lipo -create "$OUT/obj/facespike-x86_64" "$OUT/obj/facespike-arm64" -o "$OUT/facespike"
if [ "$(basename "${LIBS[0]}")" = "$(basename "${LIBS[1]}")" ]; then
  xcrun lipo -create "${LIBS[0]}" "${LIBS[1]}" -o "$OUT/lib/$(basename "${LIBS[0]}")"
else
  cp "${LIBS[0]}" "${LIBS[1]}" "$OUT/lib/"
fi
# macOS before 10.14.4 has no Swift runtime of its own: it goes in lib/ (as PhotoLab.app embeds it).
xcrun swift-stdlib-tool --copy --scan-executable "$OUT/facespike" --platform macosx --destination "$OUT/lib"
N=$(ls "$OUT/lib" | grep -c '^libswift' || true)
echo "facespike: $N Swift runtime libraries in lib/ (for 10.13 - 10.14.3)"
[ "$N" -gt 0 ] || { echo "facespike: no Swift runtime could be copied - it would not start on 10.13"; exit 1; }
cp "$HERE/README.txt" "$OUT/"
rm -rf "$OUT/obj"
echo "facespike: built"
for f in "$OUT/facespike" "$OUT"/lib/*.dylib; do
  echo "== $(basename "$f")"
  xcrun lipo -info "$f"
  otool -l "$f" | grep -A4 -E 'LC_VERSION_MIN_MACOSX|LC_BUILD_VERSION' | grep -E 'cmd |version|minos|platform' || true
  otool -L "$f" | sed -n '2,6p'
done
