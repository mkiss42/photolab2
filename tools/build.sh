#!/bin/bash
# tools/build.sh <legacy|modern> [--no-python] [--no-dmg] [--no-selftest]
#
# Builds build/PhotoLab.app (universal: x86_64 + arm64) and build/PhotoLab.dmg.
# Writes build/build-log.txt: plain ASCII, numbered lines (B0001...), failures as E-BUILD-n.
#
# Python runtime for the brain: python-build-standalone, one per architecture, fetched by
# tools/fetch_python.sh into build/python-cache (needs network the first time).
# --no-python builds without it (the app then reports "Brain: not available").

set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

PROFILE="${1:-}"
shift || true
WITH_PYTHON=1; WITH_DMG=1; WITH_SELFTEST=1
for a in "$@"; do
  case "$a" in
    --no-python) WITH_PYTHON=0 ;;
    --no-dmg) WITH_DMG=0 ;;
    --no-selftest) WITH_SELFTEST=0 ;;
    *) echo "unknown option $a"; exit 64 ;;
  esac
done

BUILD="$ROOT/build"
mkdir -p "$BUILD"
LOG="$BUILD/build-log.txt"
RAW="$BUILD/build-raw.txt"
: > "$LOG"; : > "$RAW"
N=0
note() { N=$((N+1)); printf 'B%04d %s\n' "$N" "$*" | tee -a "$LOG"; }
fail() { note "$1 FAILED: $2"; note "BUILD FAILED ($1) - last lines of build/build-raw.txt follow"; tail -n 40 "$RAW" | sed 's/^/RAW /' | tee -a "$LOG"; exit 1; }

PROFILE_FILE="$ROOT/profiles/$PROFILE.env"
[ -f "$PROFILE_FILE" ] || { echo "usage: tools/build.sh <legacy|modern>"; exit 64; }
# shellcheck disable=SC1090
source "$PROFILE_FILE"

VERSION="$(tr -d '[:space:]' < VERSION)"
note "PhotoLab $VERSION profile=$PROFILE_NAME"
note "Host: macOS $(sw_vers -productVersion 2>/dev/null) $(uname -m)"

# ---- Toolchain -----------------------------------------------------------------------------
command -v xcrun >/dev/null 2>&1 || fail "E-BUILD-0" "xcrun not found (install Xcode)"
XCODE_VER="$(xcodebuild -version 2>/dev/null | head -1 | awk '{print $2}')"
XCODE_MAJOR="${XCODE_VER%%.*}"
note "Xcode: $XCODE_VER ($(xcode-select -p 2>/dev/null))"
if [ -z "$XCODE_MAJOR" ] || [ "$XCODE_MAJOR" -gt "$XCODE_MAX_MAJOR" ] || [ "$XCODE_MAJOR" -lt "$XCODE_MIN_MAJOR" ]; then
  fail "E-BUILD-0" "profile $PROFILE_NAME needs Xcode $XCODE_MIN_MAJOR to $XCODE_MAX_MAJOR, found ${XCODE_VER:-none}. Select another with: export DEVELOPER_DIR=/Applications/Xcode_XX.app/Contents/Developer"
fi
SWIFTC="$(xcrun -f swiftc)"
SDK="$(xcrun --sdk macosx --show-sdk-path)"
note "swiftc: $("$SWIFTC" --version 2>&1 | head -1)"
note "SDK: $SDK"

# ---- Guards --------------------------------------------------------------------------------
bash tools/check_mutations.sh >> "$RAW" 2>&1 || fail "E-BUILD-1" "file-safety guard (Swift): see build-raw.txt"
note "guard: Swift file-changing APIs only in the allowed files"
bash tools/check_compat.sh >> "$RAW" 2>&1 || fail "E-BUILD-1" "10.13 compatibility guard: see build-raw.txt"
note "guard: no Swift features that need macOS 10.15+"
bash tools/check_elvis.sh >> "$RAW" 2>&1 || fail "E-BUILD-1" "Elvis guard: see build-raw.txt"
note "guard: only Core/ElvisClient.swift talks to Elvis (plugins through PhotoLab; changes only as checked functions)"

# ---- Compile -------------------------------------------------------------------------------
SOURCES=()
# alpha.53: plugins (Sources/Plugins/<name>, with Sources/PluginKit) are separate programs, built below.
while IFS= read -r f; do SOURCES+=("$f"); done < <(find Sources -name '*.swift' ! -path 'Sources/Plugins/*' ! -path 'Sources/PluginKit/*' ! -path 'Sources/Helpers/*' | sort)
note "sources: ${#SOURCES[@]} Swift files"
OBJ="$BUILD/obj"; rm -rf "$OBJ"; mkdir -p "$OBJ"
RPATH_FLAGS=()
if [ "$EMBED_SWIFT_RUNTIME" = 1 ]; then
  RPATH_FLAGS=(-Xlinker -rpath -Xlinker @executable_path/../Frameworks)
fi
CLANG="$(xcrun -f clang)"
# PhotoLab P22: the face engine's runtime (tools/fetch_onnxruntime.sh). Without it the app is built
# with a stub engine (no faces) - never a failed build.
ORT=Vendor/onnxruntime
if [ -f "$ORT/include/onnxruntime_c_api.h" ] && [ -f "$ORT/x86_64/libonnxruntime.dylib" ] && [ -f "$ORT/arm64/libonnxruntime.dylib" ]; then
  HAVE_ORT=1; note "face engine: onnxruntime $(basename "$(readlink "$ORT/x86_64/libonnxruntime.dylib")") (x86_64), $(basename "$(readlink "$ORT/arm64/libonnxruntime.dylib")") (arm64)"
else
  HAVE_ORT=0; note "WARN face engine: onnxruntime not in Vendor/onnxruntime (run tools/fetch_onnxruntime.sh) - built without faces"
fi
for pair in "x86_64:$TARGET_X86_64" "arm64:$TARGET_ARM64"; do
  ARCH="${pair%%:*}"; TARGET="${pair#*:}"
  # 1.0.0-alpha.22 Archives: PhotoLab's own SQLite (Find Anything's indexes use FTS5 trigram tables,
  # which the SQLite in macOS 10.13 cannot read). Same version and options as Find Anything 2.1.
  # SQLite never changes between builds: its object file is kept in build/cache/sqlite under a key made
  # of the compiler, the target, the options and the source itself (anything different = compiled again).
  SQLITE_OPTS=(-O2 -target "$TARGET" -isysroot "$SDK" -w
      -DSQLITE_ENABLE_FTS5 -DSQLITE_THREADSAFE=2 -DSQLITE_DEFAULT_WAL_SYNCHRONOUS=1 -DSQLITE_OMIT_LOAD_EXTENSION
      -DSQLITE_DEFAULT_MEMSTATUS=0 -DSQLITE_MAX_EXPR_DEPTH=0)
  SQLITE_CACHE="$BUILD/cache/sqlite"; mkdir -p "$SQLITE_CACHE"
  SQLITE_KEY="$({ "$CLANG" --version; echo "${SQLITE_OPTS[*]}"; cat Vendor/SQLite/sqlite3.c Vendor/SQLite/sqlite3.h; } | shasum | cut -c1-16)"
  SQLITE_KEPT="$SQLITE_CACHE/sqlite3-$ARCH-$SQLITE_KEY.o"
  if [ -f "$SQLITE_KEPT" ] && cp "$SQLITE_KEPT" "$OBJ/sqlite3-$ARCH.o"; then
    note "sqlite $ARCH: ok (kept from an earlier build, $SQLITE_KEY)"
  elif "$CLANG" -c "${SQLITE_OPTS[@]}" Vendor/SQLite/sqlite3.c -o "$OBJ/sqlite3-$ARCH.o" >> "$RAW" 2>&1; then
    rm -f "$SQLITE_CACHE/sqlite3-$ARCH-"*.o
    cp "$OBJ/sqlite3-$ARCH.o" "$SQLITE_KEPT" || true
    note "sqlite $ARCH: ok"
  else
    fail "E-BUILD-2" "SQLite (C) did not compile ($ARCH)"
  fi
  ORT_LINK=()
  if [ "$HAVE_ORT" = 1 ]; then
    "$CLANG" -c -O2 -target "$TARGET" -isysroot "$SDK" -Wall -I "$ORT/include" Vendor/ORTGlue/ort_glue.c -o "$OBJ/ortglue-$ARCH.o" >> "$RAW" 2>&1 \
      || fail "E-BUILD-2" "face engine glue (C) did not compile ($ARCH)"
    ORT_LINK=(-Xlinker -L"$ORT/$ARCH" -Xlinker -lonnxruntime -Xlinker -rpath -Xlinker @executable_path/../Frameworks)
  else
    "$CLANG" -c -O2 -target "$TARGET" -isysroot "$SDK" -Wall -DPL_NO_ORT Vendor/ORTGlue/ort_glue.c -o "$OBJ/ortglue-$ARCH.o" >> "$RAW" 2>&1 \
      || fail "E-BUILD-2" "face engine stub (C) did not compile ($ARCH)"
  fi
  if "$SWIFTC" -O -wmo -swift-version 5 -module-name PhotoLab \
      -sdk "$SDK" -target "$TARGET" -I Vendor/SQLite -Xlinker "$OBJ/sqlite3-$ARCH.o" \
      -I Vendor/ORTGlue -Xlinker "$OBJ/ortglue-$ARCH.o" ${ORT_LINK[@]+"${ORT_LINK[@]}"} \
      -framework AppKit -framework Quartz -framework NetFS -framework QuickLook -framework AVKit \
      ${RPATH_FLAGS[@]+"${RPATH_FLAGS[@]}"} \
      "${SOURCES[@]}" -o "$OBJ/PhotoLab-$ARCH" >> "$RAW" 2>&1; then
    note "compile $ARCH ($TARGET): ok"
  else
    grep -E 'error:' "$RAW" | head -40 | while IFS= read -r l; do note "  $l"; done
    fail "E-BUILD-2" "Swift compile error ($ARCH)"
  fi
done

# ---- App bundle ----------------------------------------------------------------------------
APP="$BUILD/PhotoLab.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Frameworks"
lipo -create "$OBJ/PhotoLab-x86_64" "$OBJ/PhotoLab-arm64" -output "$APP/Contents/MacOS/PhotoLab" >> "$RAW" 2>&1 \
  || fail "E-BUILD-3" "lipo could not make the universal binary"
note "universal binary: $(lipo -archs "$APP/Contents/MacOS/PhotoLab")"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>PhotoLab</string>
  <key>CFBundleDisplayName</key><string>PhotoLab</string>
  <key>CFBundleIdentifier</key><string>com.smp.photolab</string>
  <key>CFBundleExecutable</key><string>PhotoLab</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>LSMinimumSystemVersion</key><string>$MIN_SYSTEM</string>
  <key>LSMinimumSystemVersionByArchitecture</key>
  <dict><key>x86_64</key><string>$MIN_SYSTEM</string><key>arm64</key><string>${TARGET_ARM64##*macosx}</string></dict>
  <key>NSHighResolutionCapable</key><true/>
  <key>CFBundleIconFile</key><string>PhotoLab</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.photography</string>
  <key>NSHumanReadableCopyright</key><string>Internal tool. Based on Find 0.18.16.</string>
  <key>CFBundleDocumentTypes</key>
  <array><dict>
    <key>CFBundleTypeName</key><string>InstaBinder Binder</string>
    <key>CFBundleTypeRole</key><string>Editor</string>
    <key>LSHandlerRank</key><string>Owner</string>
    <key>LSItemContentTypes</key><array><string>com.smp.photolab.instabinder</string></array>
  </dict><dict>
    <key>CFBundleTypeName</key><string>Folder or file</string>
    <key>CFBundleTypeRole</key><string>Viewer</string>
    <key>LSHandlerRank</key><string>Alternate</string>
    <key>LSItemContentTypes</key><array><string>public.folder</string><string>public.item</string></array>
  </dict></array>
  <key>NSCameraUsageDescription</key><string>PhotoLab's Faces > Identify from Camera takes one picture with the camera (a print or newspaper held up) and names the faces in it.</string>
  <key>NSAppleEventsUsageDescription</key><string>PhotoLab asks Finder to show Get Info windows.</string>
  <key>NSLocalNetworkUsageDescription</key><string>PhotoLab finds the other PhotoLabs of the lab on the office network: to keep one face database, to refresh pictures and folders another Mac changed, and to search Archives another Mac shares.</string>
  <key>NSBonjourServices</key><array><string>_photolab-arch._tcp</string><string>_photolab._tcp</string></array>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>UTExportedTypeDeclarations</key>
  <array><dict>
    <key>UTTypeIdentifier</key><string>com.smp.photolab.plugin</string>
    <key>UTTypeDescription</key><string>PhotoLab Plugin</string>
    <key>UTTypeConformsTo</key><array><string>com.apple.package</string><string>public.directory</string></array>
    <key>UTTypeTagSpecification</key><dict><key>public.filename-extension</key><array><string>photolabplugin</string></array></dict>
  </dict><dict>
    <key>UTTypeIdentifier</key><string>com.smp.photolab.instabinder</string>
    <key>UTTypeDescription</key><string>InstaBinder Binder</string>
    <key>UTTypeConformsTo</key><array><string>public.json</string><string>public.data</string></array>
    <key>UTTypeTagSpecification</key><dict><key>public.filename-extension</key><array><string>instabinder</string></array></dict>
  </dict></array>
  <key>NSSupportsAutomaticGraphicsSwitching</key><true/>
</dict>
</plist>
PLIST
note "Info.plist: version $VERSION, minimum macOS $MIN_SYSTEM"

if [ "$EMBED_SWIFT_RUNTIME" = 1 ]; then
  xcrun swift-stdlib-tool --copy --scan-executable "$APP/Contents/MacOS/PhotoLab" \
      --platform macosx --destination "$APP/Contents/Frameworks" >> "$RAW" 2>&1
  COUNT=$(ls "$APP/Contents/Frameworks" 2>/dev/null | grep -c '^libswift' || true)
  if [ "$COUNT" -gt 0 ]; then
    note "Swift runtime for macOS < 10.14.4: $COUNT libraries embedded"
  else
    fail "E-BUILD-4" "no Swift runtime libraries could be embedded; the app would not start on 10.13-10.14.3"
  fi
fi

# PhotoLab P22: onnxruntime next to the Swift runtime (each slice of the app loads its own).
if [ "$HAVE_ORT" = 1 ]; then
  for ORT_ARCH in x86_64 arm64; do
    ORT_NAME="$(basename "$(readlink "$ORT/$ORT_ARCH/libonnxruntime.dylib")")"
    cp "$ORT/$ORT_ARCH/$ORT_NAME" "$APP/Contents/Frameworks/$ORT_NAME" || fail "E-BUILD-3" "onnxruntime ($ORT_ARCH) could not be bundled"
  done
  cp "$ORT/LICENSE.txt" "$APP/Contents/Resources/onnxruntime-LICENSE.txt" 2>/dev/null || true
  # InsightFace's mean face for the head pose (tools/fetch_meanshape.sh).
  if [ -f Vendor/insightface/meanshape_68.json ]; then
    cp Vendor/insightface/meanshape_68.json "$APP/Contents/Resources/meanshape_68.json"
    note "face engine: mean face shape bundled (head pose)"
  else
    note "WARN face engine: no Vendor/insightface/meanshape_68.json (tools/fetch_meanshape.sh) - no head pose"
  fi
  note "face engine: onnxruntime bundled (models are not: Faces > Face Models Folder)"
fi

# ExifTool (Perl, run by /usr/bin/perl): metadata reading/writing (Find's ExifToolServer).
# alpha.139: the Elvis wordmark (two grey masks; PhotoLab tints them)
cp -R Resources/Elvis "$APP/Contents/Resources/Elvis" || fail "E-BUILD-1" "copy Resources/Elvis"
# alpha.142: the release notes, for What's New after an update (Help > What's New...)
cp docs/CHANGES.md "$APP/Contents/Resources/CHANGES.md" || fail "E-BUILD-1" "copy docs/CHANGES.md"
if [ -f Resources/exiftool/exiftool ] && cp -R Resources/exiftool "$APP/Contents/Resources/exiftool"; then
  note "ExifTool bundled: $(/usr/bin/perl "$APP/Contents/Resources/exiftool/exiftool" -config "" -ver 2>&1 | head -1)"
else
  fail "E-BUILD-3" "ExifTool could not be bundled"
fi
if iconutil -c icns Resources/PhotoLab.iconset -o "$APP/Contents/Resources/PhotoLab.icns" >> "$RAW" 2>&1; then
  note "icon: ok"
else
  note "WARN icon could not be built (generic icon)"
fi
# The Python brain is not wired into the Find-based app yet (PLAN.md): not bundled.
note "brain: not bundled in this phase"

# ---- The Contact Sheet Dock icon (alpha.95) ---------------------------------------------------
# A small app inside PhotoLab (Sources/Helpers/SheetDock): PhotoLab starts it as a second Dock icon; what is
# dropped on it opens in a contact sheet tab. It uses PhotoLab's own Swift runtime (rpath up to the app's
# Frameworks) and is signed before the app around it.
HELPER="$APP/Contents/Helpers/PhotoLab Contact Sheet.app"
HEXE=PhotoLabContactSheet
mkdir -p "$HELPER/Contents/MacOS" "$HELPER/Contents/Resources"
HRPATH=()
if [ "$EMBED_SWIFT_RUNTIME" = 1 ]; then HRPATH=(-Xlinker -rpath -Xlinker @executable_path/../../../../Frameworks); fi
for pair in "x86_64:$TARGET_X86_64" "arm64:$TARGET_ARM64"; do
  ARCH="${pair%%:*}"; TARGET="${pair#*:}"
  if "$SWIFTC" -O -wmo -swift-version 5 -module-name SheetDock -sdk "$SDK" -target "$TARGET" -framework AppKit \
      ${HRPATH[@]+"${HRPATH[@]}"} Sources/Helpers/SheetDock/*.swift -o "$OBJ/sheetdock-$ARCH" >> "$RAW" 2>&1; then
    note "Contact Sheet Dock icon compile $ARCH: ok"
  else
    grep -E 'error:' "$RAW" | tail -20 | while IFS= read -r l; do note "  $l"; done
    fail "E-BUILD-19" "the Contact Sheet Dock icon: Swift compile error ($ARCH)"
  fi
done
lipo -create "$OBJ/sheetdock-x86_64" "$OBJ/sheetdock-arm64" -output "$HELPER/Contents/MacOS/$HEXE" >> "$RAW" 2>&1 \
  || fail "E-BUILD-19" "the Contact Sheet Dock icon: lipo failed"
cat > "$HELPER/Contents/Info.plist" <<HPLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>PhotoLab Contact Sheet</string>
  <key>CFBundleDisplayName</key><string>PhotoLab Contact Sheet</string>
  <key>CFBundleIdentifier</key><string>com.smp.photolab.sheetdock</string>
  <key>CFBundleExecutable</key><string>$HEXE</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>LSMinimumSystemVersion</key><string>$MIN_SYSTEM</string>
  <key>LSMinimumSystemVersionByArchitecture</key>
  <dict><key>x86_64</key><string>$MIN_SYSTEM</string><key>arm64</key><string>${TARGET_ARM64##*macosx}</string></dict>
  <key>LSMultipleInstancesProhibited</key><true/>
  <key>NSHighResolutionCapable</key><true/>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>CFBundleDocumentTypes</key>
  <array><dict>
    <key>CFBundleTypeName</key><string>Folder or file</string>
    <key>CFBundleTypeRole</key><string>Viewer</string>
    <key>LSHandlerRank</key><string>None</string>
    <key>LSItemContentTypes</key><array><string>public.folder</string><string>public.item</string></array>
  </dict></array>
</dict>
</plist>
HPLIST
plutil -lint "$HELPER/Contents/Info.plist" >> "$RAW" 2>&1 || fail "E-BUILD-19" "the Contact Sheet Dock icon: Info.plist is not valid"
# alpha.144 (user): the Contact Sheet Dock icon is the chosen artwork (Resources/SheetDock.iconset, drawn from
# Resources/SheetDock-icon.svg); the drawn one (tools/sheetdock_icon) stays as the fallback
SHEETICON="$OBJ/make_sheet_icon"
if iconutil -c icns Resources/SheetDock.iconset -o "$HELPER/Contents/Resources/AppIcon.icns" >> "$RAW" 2>&1; then
  note "Contact Sheet Dock icon: icon ok"
elif "$SWIFTC" -O -sdk "$SDK" tools/sheetdock_icon/make_sheet_icon.swift -o "$SHEETICON" >> "$RAW" 2>&1 \
   && "$SHEETICON" "$OBJ/SheetDock.iconset" >> "$RAW" 2>&1 \
   && iconutil -c icns "$OBJ/SheetDock.iconset" -o "$HELPER/Contents/Resources/AppIcon.icns" >> "$RAW" 2>&1; then
  note "WARN the Contact Sheet Dock icon's artwork could not be used: the drawn one instead"
else
  note "WARN the Contact Sheet Dock icon's icon could not be drawn (generic icon)"
fi
if [ "$EMBED_SWIFT_RUNTIME" = 1 ]; then
  xcrun swift-stdlib-tool --copy --scan-executable "$HELPER/Contents/MacOS/$HEXE" \
      --platform macosx --destination "$APP/Contents/Frameworks" >> "$RAW" 2>&1
fi
codesign --force --sign - "$HELPER" >> "$RAW" 2>&1 || fail "E-BUILD-5" "codesign failed on the Contact Sheet Dock icon"
note "Contact Sheet Dock icon: $(lipo -archs "$HELPER/Contents/MacOS/$HEXE"), signed"

# ---- Sign ----------------------------------------------------------------------------------
# Inside out: every Mach-O file (Python runtimes, extension modules, Swift runtime) on its own,
# then the app itself. No --deep: it only understands nested bundles.
SIGNED=0
while IFS= read -r -d '' f; do
  if file -b "$f" | grep -q 'Mach-O'; then
    codesign --force --sign - "$f" >> "$RAW" 2>&1 || fail "E-BUILD-5" "codesign failed on ${f#$APP/}"
    SIGNED=$((SIGNED+1))
  fi
done < <(find "$APP/Contents/Resources" "$APP/Contents/Frameworks" -type f -print0)
if codesign --force --sign - "$APP" >> "$RAW" 2>&1 && codesign --verify --strict "$APP" >> "$RAW" 2>&1; then
  note "codesign (ad-hoc): ok, $SIGNED nested binaries signed, app verified"
else
  fail "E-BUILD-5" "codesign failed on the app bundle"
fi

# ---- Plugins (alpha.53, P23) -----------------------------------------------------------------
# Each Sources/Plugins/<Name> is its own program (with Sources/PluginKit and the shared protocol file),
# packed as build/Plugins/<plugin name>.photolabplugin; the disk image carries them in its Plugins folder.
PLUGINS_OUT="$BUILD/Plugins"; rm -rf "$PLUGINS_OUT"; mkdir -p "$PLUGINS_OUT"
ICONTOOL="$OBJ/make_icon"
"$SWIFTC" -O -sdk "$SDK" tools/plugin_icons/make_icon.swift -o "$ICONTOOL" >> "$RAW" 2>&1 || ICONTOOL=""
for PDIR in Sources/Plugins/*/; do
  PN="$(basename "$PDIR")"
  MAN="${PDIR}plugin.json"
  [ -f "$MAN" ] || fail "E-BUILD-16" "plugin $PN has no plugin.json"
  PNAME="$(plutil -extract name raw -o - "$MAN")"; PID="$(plutil -extract id raw -o - "$MAN")"; PEXE="$(plutil -extract executable raw -o - "$MAN")"
  PSRC=(Sources/PluginKit/*.swift Sources/Core/PluginProtocol.swift "${PDIR}"*.swift)
  # alpha.147 (user): File Router is part of Turnover too (and stays a plugin of its own): its sources (not its
  # main.swift), its page and its Info keys go into Turnover as well
  if [ "$PN" = TurnoverQC ]; then
    for f in Sources/Plugins/FileRouter/*.swift; do [ "$(basename "$f")" = main.swift ] || PSRC+=("$f"); done
  fi
  for pair in "x86_64:$TARGET_X86_64" "arm64:$TARGET_ARM64"; do
    ARCH="${pair%%:*}"; TARGET="${pair#*:}"
    # A plugin's program is kept in build/cache/plugins (like SQLite) under a key made of the compiler, the
    # SDK, the options and every source file it is built from; any difference = compiled again. Its
    # version is not in the program (read from Info.plist, written below on every build).
    PFLAGS=(-O -wmo -swift-version 5 -module-name "$PN" -sdk "$SDK" -target "$TARGET" -framework AppKit ${RPATH_FLAGS[@]+"${RPATH_FLAGS[@]}"})
    PCACHE="$BUILD/cache/plugins"; mkdir -p "$PCACHE"
    PKEY="$({ "$SWIFTC" --version 2>&1; echo "${PFLAGS[*]}"; for f in "${PSRC[@]}"; do echo "== $f"; cat "$f"; done; } | shasum | cut -c1-16)"
    PKEPT="$PCACHE/plugin-$PN-$ARCH-$PKEY"
    if [ -f "$PKEPT" ] && cp "$PKEPT" "$OBJ/plugin-$PN-$ARCH"; then
      note "plugin $PN compile $ARCH: ok (kept from an earlier build, $PKEY)"
    elif "$SWIFTC" "${PFLAGS[@]}" "${PSRC[@]}" -o "$OBJ/plugin-$PN-$ARCH" >> "$RAW" 2>&1; then
      rm -f "$PCACHE/plugin-$PN-$ARCH-"*
      cp "$OBJ/plugin-$PN-$ARCH" "$PKEPT" || true
      note "plugin $PN compile $ARCH: ok"
    else
      grep -E 'error:' "$RAW" | tail -20 | while IFS= read -r l; do note "  $l"; done
      fail "E-BUILD-16" "plugin $PN: Swift compile error ($ARCH)"
    fi
  done
  PB="$PLUGINS_OUT/$PNAME.photolabplugin"
  mkdir -p "$PB/Contents/MacOS" "$PB/Contents/Resources" "$PB/Contents/Frameworks"
  lipo -create "$OBJ/plugin-$PN-x86_64" "$OBJ/plugin-$PN-arm64" -output "$PB/Contents/MacOS/$PEXE" >> "$RAW" 2>&1 \
    || fail "E-BUILD-16" "plugin $PN: lipo failed"
  sed "s/__VERSION__/$VERSION/" "$MAN" > "$PB/Contents/Resources/plugin.json"
  cat > "$PB/Contents/Info.plist" <<PPLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>$PNAME</string>
  <key>CFBundleIdentifier</key><string>$PID</string>
  <key>CFBundleExecutable</key><string>$PEXE</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>LSMinimumSystemVersion</key><string>$MIN_SYSTEM</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
</dict>
</plist>
PPLIST
  # alpha.55: a plugin's own Info.plist keys (File Router: plain-http Elvis addresses, App Transport Security)
  PEXTRA="${PDIR}Info-extra.plist"; [ "$PN" = TurnoverQC ] && PEXTRA="Sources/Plugins/FileRouter/Info-extra.plist"
  if [ -f "$PEXTRA" ]; then sed -i '' -e "/<key>NSPrincipalClass<\/key>/r $PEXTRA" "$PB/Contents/Info.plist"; fi
  plutil -lint "$PB/Contents/Info.plist" >> "$RAW" 2>&1 || fail "E-BUILD-16" "plugin $PN: Info.plist is not valid"
  if [ -d "${PDIR}Resources" ]; then cp -R "${PDIR}Resources/." "$PB/Contents/Resources/"; fi
  if [ "$PN" = TurnoverQC ]; then cp -R Sources/Plugins/FileRouter/Resources/. "$PB/Contents/Resources/" || fail "E-BUILD-16" "plugin $PN: File Router's page could not be copied"; fi
  if [ "$PN" = TurnoverQC ]; then
    gunzip -c Resources/TurnoverQC/words.txt.gz > "$PB/Contents/Resources/tqc-words.txt" || fail "E-BUILD-15" "the Turnover QC word list is missing"
    [ -n "$ICONTOOL" ] && "$ICONTOOL" "$PB/Contents/Resources/icon.png" "TO" "2E7D6B" >> "$RAW" 2>&1
  fi
  if [ "$PN" = FileRouter ] && [ -n "$ICONTOOL" ]; then "$ICONTOOL" "$PB/Contents/Resources/icon.png" "FR" "3E6FA8" >> "$RAW" 2>&1; fi
  if [ "$PN" = BinderDrop ] && [ -n "$ICONTOOL" ]; then "$ICONTOOL" "$PB/Contents/Resources/icon.png" "BD" "2FA89C" >> "$RAW" 2>&1; fi
  if [ "$PN" = Deliver ] && [ -n "$ICONTOOL" ]; then "$ICONTOOL" "$PB/Contents/Resources/icon.png" "EX" "B4632E" >> "$RAW" 2>&1; fi
  if [ "$PN" = InstaBinder ] && [ -n "$ICONTOOL" ]; then "$ICONTOOL" "$PB/Contents/Resources/icon.png" "IB" "7A4FA8" >> "$RAW" 2>&1; fi
  if [ "$PN" = Approved ] && [ -n "$ICONTOOL" ]; then "$ICONTOOL" "$PB/Contents/Resources/icon.png" "AP" "3B8F4F" >> "$RAW" 2>&1; fi
  if [ "$EMBED_SWIFT_RUNTIME" = 1 ]; then
    xcrun swift-stdlib-tool --copy --scan-executable "$PB/Contents/MacOS/$PEXE" --platform macosx --destination "$PB/Contents/Frameworks" >> "$RAW" 2>&1
  fi
  while IFS= read -r -d '' f; do
    if file -b "$f" | grep -q 'Mach-O'; then codesign --force --sign - "$f" >> "$RAW" 2>&1 || fail "E-BUILD-5" "codesign failed in plugin $PN"; fi
  done < <(find "$PB/Contents/Frameworks" -type f -print0)
  codesign --force --sign - "$PB" >> "$RAW" 2>&1 || fail "E-BUILD-5" "codesign failed on plugin $PN"
  note "plugin: $PNAME.photolabplugin ($(du -sh "$PB" | cut -f1), $(lipo -archs "$PB/Contents/MacOS/$PEXE"))"
done

# ---- Self-tests (Find's): Safety Self-Check, Search, Index, Photo Metadata ----------------
if [ "$WITH_SELFTEST" = 1 ]; then
  EXE="$APP/Contents/MacOS/PhotoLab"
  VOUT="$("$EXE" --version 2>&1)"
  note "version check: $VOUT"
  case "$VOUT" in PhotoLab*) ;; *) fail "E-BUILD-7" "the built app did not start" ;; esac
  # alpha.30: the version the app shows (About, logs) must be the one in VERSION.
  [ "$VOUT" = "PhotoLab $VERSION" ] || fail "E-BUILD-14" "the app says '$VOUT' but VERSION is $VERSION: update App.version in Sources/App/Services.swift"
  RUNNERS=("native")
  if [ "$(uname -m)" = "arm64" ] && arch -x86_64 /usr/bin/true >/dev/null 2>&1; then RUNNERS+=("x86_64"); fi
  # alpha.95: the Contact Sheet Dock icon starts (and finds its Swift runtime) on both architectures.
  HX="$APP/Contents/Helpers/PhotoLab Contact Sheet.app/Contents/MacOS/PhotoLabContactSheet"
  for R in "${RUNNERS[@]}"; do
    if [ "$R" = native ]; then HOUT="$("$HX" --version 2>&1)"; else HOUT="$(arch -x86_64 "$HX" --version 2>&1)"; fi
    note "[$R] Contact Sheet Dock icon: $HOUT"
    [ "$HOUT" = "PhotoLab Contact Sheet $VERSION" ] || fail "E-BUILD-19" "the Contact Sheet Dock icon did not start ($R)"
  done
  for R in "${RUNNERS[@]}"; do
    for T in selfcheck searchtest indextest phototest archivetest elvistest; do
      ST="$BUILD/$T-$R.txt"
      if [ "$R" = native ]; then "$EXE" --$T > "$ST" 2>&1; else arch -x86_64 "$EXE" --$T > "$ST" 2>&1; fi
      RC=$?
      SUM="$(grep -iE 'passed|failed|PASS|FAIL' "$ST" | tail -n 1)"
      note "[$R] $T rc=$RC ${SUM}"
      grep -E '^(L[0-9]+ )?(FAIL|E-|W-)' "$ST" | head -n 20 | while IFS= read -r l; do note "[$R]   $l"; done
      if [ "$T" = phototest ]; then
        [ $RC -eq 2 ] && fail "E-BUILD-11" "photo metadata self-test: a file changed while being read ($R)"
      elif [ $RC -ne 0 ]; then
        tail -n 30 "$ST" >> "$RAW"
        fail "E-BUILD-8" "$T failed ($R)"
      fi
    done
  done
  # alpha.53 (P23): each plugin - PhotoLab starts it and they agree (manifest, describe, shutdown); the
  # Turnover QC plugin's own check on a made-up job (it only reads: the job must stay unchanged).
  FIX="$BUILD/tqc-fixture/20260101_Event_Test"; rm -rf "$BUILD/tqc-fixture"
  mkdir -p "$FIX/01 Raws" "$FIX/02 Selects"
  tqc_xmp() {  # $1 Supp Cats (li elements), $2 caption
    printf '%s' "<x:xmpmeta xmlns:x=\"adobe:ns:meta/\"><rdf:RDF xmlns:rdf=\"http://www.w3.org/1999/02/22-rdf-syntax-ns#\"><rdf:Description rdf:about=\"\" xmlns:photoshop=\"http://ns.adobe.com/photoshop/1.0/\" xmlns:dc=\"http://purl.org/dc/elements/1.1/\" photoshop:Headline=\"Test\"><photoshop:SupplementalCategories><rdf:Bag>$1</rdf:Bag></photoshop:SupplementalCategories><dc:description><rdf:Alt><rdf:li xml:lang=\"x-default\">$2</rdf:li></rdf:Alt></dc:description></rdf:Description></rdf:RDF></x:xmpmeta>"
  }
  printf x > "$FIX/01 Raws/DSC_0001.NEF"; tqc_xmp "<rdf:li>Event</rdf:li><rdf:li>Test</rdf:li>" "The guests arrivd" > "$FIX/01 Raws/DSC_0001.xmp"
  printf x > "$FIX/01 Raws/DSC_0001.JPG"
  printf x > "$FIX/01 Raws/DSC_0002.NEF"; tqc_xmp "<rdf:li>event</rdf:li><rdf:li>Test</rdf:li>" "#####FILL#####" > "$FIX/01 Raws/DSC_0002.xmp"
  printf x > "$FIX/01 Raws/DSC_0003.NEF"; printf x > "$FIX/01 Raws/DSC_0009.JPG"; printf x > "$FIX/02 Selects/Best shot!.jpg"
  # File Router's made-up drops (its self-test uses a stand-in Elvis and stand-in PhotoLab: nothing is sent or copied)
  FRF="$BUILD/fr-fixture"; rm -rf "$FRF"
  mkdir -p "$FRF/drop" "$FRF/dupe" "$FRF/folders/Dirty" "$FRF/folders/Clean/Sub" "$FRF/shortcut/src/Dir/Inner" "$FRF/shortcut/dest/Dir/Inner"
  for x in drop/A_0001.jpg drop/A_0002.jpg dupe/A_0001.jpg drop/B_0001.dng drop/notes.txt folders/Dirty/y.jpg folders/Dirty/y.xmp folders/Clean/Sub/x.jpg \
           shortcut/src/one.txt shortcut/src/Dir/two.txt shortcut/src/Dir/Inner/three.txt shortcut/dest/one.txt shortcut/dest/Dir/Inner/three.txt; do
    printf x > "$FRF/$x"
  done
  # BinderDrop's made-up photos (its self-test uses a stand-in InDesign and stand-in PhotoLab: nothing is made or moved)
  BDF="$BUILD/bd-fixture"; rm -rf "$BDF"; mkdir -p "$BDF/in" "$BDF/complete"
  for n in 1 2 3 4; do printf x > "$BDF/in/20261010_IAS Anniv_Public Speaker_0LA000$n.jpg"; done
  printf '\377\330\377\340 some jpeg body \377\331' > "$BDF/complete/full.jpg"
  printf '\377\330\377\340 some jpeg body' > "$BDF/complete/half.jpg"
  # Deliver's made-up drop (its self-test uses a stand-in Photoshop, DNG Converter and PhotoLab: nothing is made)
  DLF="$BUILD/dl-fixture"; rm -rf "$DLF"; mkdir -p "$DLF/in" "$DLF/out"
  for x in in/A.NEF in/A.JPG in/B.CR2 in/C.dng in/notes.txt in/.hidden.jpg out/A_Inet.jpg; do printf x > "$DLF/$x"; done
  # InstaBinder's made-up drop (alpha.110): pictures, a text file, a hidden file and a subfolder (not read)
  IBF="$BUILD/ib-fixture"; rm -rf "$IBF"; mkdir -p "$IBF/in/sub"
  for x in "in/20261204_Job_DSC_0002.jpg" "in/20261204_Job_DSC_0001.JPG" "in/20261204_Job_DSC_0010.tif" in/notes.txt in/.hidden.jpg in/sub/inner.jpg; do printf x > "$IBF/$x"; done
  # alpha.133: Live Binder's watched folder: a whole JPEG, one still being copied (no end), a hidden one, a z_ folder
  # and a folder inside (offered only when its folders are watched)
  mkdir -p "$IBF/live/inner" "$IBF/live/z_Previous Versions"
  printf '\377\330\377\340\000\004\001\002\377\332\000\002\005\377\331' > "$IBF/live/whole.jpg"
  printf '\377\330\377\340\000\004\001\002\377\332' > "$IBF/live/half.jpg"
  for x in live/.hidden.jpg live/inner/inner.jpg "live/z_Previous Versions/old.jpg" live/notes.txt; do printf x > "$IBF/$x"; done
  # alpha.113: an IDML (a zip) whose designmap.xml carries InstaBinder's label, read without InDesign
  ( cd "$IBF" && printf '<?xml version="1.0" encoding="UTF-8"?><Document><Properties><Label><KeyValuePair Key="instabinder" Value="{&quot;instabinder&quot;:1,&quot;name&quot;:&quot;Label Test&quot;,&quot;pages&quot;:[{&quot;id&quot;:&quot;p1&quot;,&quot;images&quot;:[&quot;/x/a.jpg&quot;]}]}"/></Label></Properties></Document>' > designmap.xml && zip -q label.idml designmap.xml && rm designmap.xml )
  # alpha.132: the Approved plugin's made-up folder: PSB / flat PSD twins (headers only), PSDs whose resources or
  # layers differ, a link, a name already taken, a picture whose backup the stand-in PhotoLab refuses
  APF="$BUILD/ap-fixture"; rm -rf "$APF"; mkdir -p "$APF/twins" "$APF/digest" "$APF/flow"
  ap_head() { printf '8BPS\000\00'"$1"'\000\000\000\000\000\000\000\003\000\000\000\002\000\000\000\002\000\010\000\003'; }
  for f in twins/X_ABC1.psb twins/Y_ABC2.psb twins/Z_ABC3.psb twins/Z_ABC3.psd flow/lone_ABC7.psb; do ap_head 2 > "$APF/$f"; done
  for f in twins/X_ABC1_Flat.psd twins/W_ABC5.psd; do ap_head 1 > "$APF/$f"; done
  { ap_head 1; printf '\000\000\000\000\000\000\000\004ABCDLAYERS'; } > "$APF/digest/a.psd"
  { ap_head 1; printf '\000\000\000\000\000\000\000\006ABCDEFLAYERS'; } > "$APF/digest/b.psd"
  { ap_head 1; printf '\000\000\000\000\000\000\000\004ABCDLAYERX'; } > "$APF/digest/c.psd"
  ln -s ../twins/X_ABC1_Flat.psd "$APF/flow/link.psd"
  for f in "flow/conf_ABC8.jpg" "flow/conf_ABC8_JS Appd.jpg" "flow/plain_ABC9.jpg"; do printf '\377\330\377\340\000\004\001\002\377\332\000\002\005\377\331' > "$APF/$f"; done
  for PB in "$BUILD"/Plugins/*.photolabplugin; do
    [ -d "$PB" ] || continue
    PNM="$(basename "$PB" .photolabplugin)"; PEXE="$(plutil -extract executable raw -o - "$PB/Contents/Resources/plugin.json")"
    for R in "${RUNNERS[@]}"; do
      ST="$BUILD/plugintest-$PEXE-$R.txt"
      if [ "$R" = native ]; then "$EXE" --plugintest "$PB" > "$ST" 2>&1; else arch -x86_64 "$EXE" --plugintest "$PB" > "$ST" 2>&1; fi
      RC=$?
      note "[$R] plugintest $PNM rc=$RC $(grep -E 'PASSED|FAILED' "$ST" | tail -n 1)"
      grep -E '^(FAIL|E-)' "$ST" | head -n 20 | while IFS= read -r l; do note "[$R]   $l"; done
      [ $RC -ne 0 ] && { tail -n 20 "$ST" >> "$RAW"; fail "E-BUILD-17" "plugin $PNM: PhotoLab and the plugin do not agree ($R)"; }
      if [ "$PEXE" = BinderDrop ]; then
        ST="$BUILD/plugin-selftest-$PEXE-$R.txt"
        if [ "$R" = native ]; then "$PB/Contents/MacOS/$PEXE" --selftest "$BDF" > "$ST" 2>&1; else arch -x86_64 "$PB/Contents/MacOS/$PEXE" --selftest "$BDF" > "$ST" 2>&1; fi
        RC=$?
        note "[$R] $PNM self-test rc=$RC $(grep -E 'PASSED|FAILED' "$ST" | tail -n 1)"
        grep -E '^FAIL' "$ST" | head -n 20 | while IFS= read -r l; do note "[$R]   $l"; done
        [ $RC -ne 0 ] && { tail -n 30 "$ST" >> "$RAW"; fail "E-BUILD-17" "plugin $PNM self-test failed ($R)"; }
      fi
      if [ "$PEXE" = InstaBinder ]; then
        ST="$BUILD/plugin-selftest-$PEXE-$R.txt"
        if [ "$R" = native ]; then "$PB/Contents/MacOS/$PEXE" --selftest "$IBF" > "$ST" 2>&1; else arch -x86_64 "$PB/Contents/MacOS/$PEXE" --selftest "$IBF" > "$ST" 2>&1; fi
        RC=$?
        note "[$R] $PNM self-test rc=$RC $(grep -E 'PASSED|FAILED' "$ST" | tail -n 1)"
        grep -E '^FAIL' "$ST" | head -n 20 | while IFS= read -r l; do note "[$R]   $l"; done
        [ $RC -ne 0 ] && { tail -n 30 "$ST" >> "$RAW"; fail "E-BUILD-17" "plugin $PNM self-test failed ($R)"; }
      fi
      if [ "$PEXE" = Deliver ]; then
        ST="$BUILD/plugin-selftest-$PEXE-$R.txt"
        if [ "$R" = native ]; then "$PB/Contents/MacOS/$PEXE" --selftest "$DLF" > "$ST" 2>&1; else arch -x86_64 "$PB/Contents/MacOS/$PEXE" --selftest "$DLF" > "$ST" 2>&1; fi
        RC=$?
        note "[$R] $PNM self-test rc=$RC $(grep -E 'PASSED|FAILED' "$ST" | tail -n 1)"
        grep -E '^FAIL' "$ST" | head -n 20 | while IFS= read -r l; do note "[$R]   $l"; done
        [ $RC -ne 0 ] && { tail -n 30 "$ST" >> "$RAW"; fail "E-BUILD-17" "plugin $PNM self-test failed ($R)"; }
      fi
      if [ "$PEXE" = FileRouter ]; then
        ST="$BUILD/plugin-selftest-$PEXE-$R.txt"
        if [ "$R" = native ]; then "$PB/Contents/MacOS/$PEXE" --selftest "$FRF" > "$ST" 2>&1; else arch -x86_64 "$PB/Contents/MacOS/$PEXE" --selftest "$FRF" > "$ST" 2>&1; fi
        RC=$?
        note "[$R] $PNM self-test rc=$RC $(grep -E 'PASSED|FAILED' "$ST" | tail -n 1)"
        grep -E '^FAIL' "$ST" | head -n 20 | while IFS= read -r l; do note "[$R]   $l"; done
        [ $RC -ne 0 ] && { tail -n 30 "$ST" >> "$RAW"; fail "E-BUILD-17" "plugin $PNM self-test failed ($R)"; }
      fi
      if [ "$PEXE" = Approved ]; then
        ST="$BUILD/plugin-selftest-$PEXE-$R.txt"
        rm -rf "$APF/store"
        if [ "$R" = native ]; then "$PB/Contents/MacOS/$PEXE" --selftest "$APF" > "$ST" 2>&1; else arch -x86_64 "$PB/Contents/MacOS/$PEXE" --selftest "$APF" > "$ST" 2>&1; fi
        RC=$?
        note "[$R] $PNM self-test rc=$RC $(grep -E 'PASSED|FAILED' "$ST" | tail -n 1)"
        grep -E '^FAIL' "$ST" | head -n 20 | while IFS= read -r l; do note "[$R]   $l"; done
        [ $RC -ne 0 ] && { tail -n 30 "$ST" >> "$RAW"; fail "E-BUILD-17" "plugin $PNM self-test failed ($R)"; }
      fi
      if [ "$PEXE" = TurnoverQC ]; then
        ST="$BUILD/plugin-selftest-$PEXE-$R.txt"
        if [ "$R" = native ]; then "$PB/Contents/MacOS/$PEXE" --selftest "$FIX" > "$ST" 2>&1; else arch -x86_64 "$PB/Contents/MacOS/$PEXE" --selftest "$FIX" > "$ST" 2>&1; fi
        RC=$?
        note "[$R] $PNM self-test rc=$RC $(grep -E 'PASSED|FAILED' "$ST" | tail -n 1)"
        grep -E '^FAIL' "$ST" | head -n 20 | while IFS= read -r l; do note "[$R]   $l"; done
        [ $RC -ne 0 ] && { tail -n 20 "$ST" >> "$RAW"; fail "E-BUILD-17" "plugin $PNM self-test failed ($R)"; }
      fi
    done
  done
  # PhotoLab P22: the face database always; the engine too when CI gives the models and a picture.
  for R in "${RUNNERS[@]}"; do
    ST="$BUILD/facetest-$R.txt"
    FA=(--facetest)
    if [ -n "${PHOTOLAB_FACE_MODELS:-}" ] && [ -n "${PHOTOLAB_FACE_PICTURE:-}" ]; then FA+=("$PHOTOLAB_FACE_MODELS" "$PHOTOLAB_FACE_PICTURE"); fi
    if [ "$R" = native ]; then "$EXE" "${FA[@]}" > "$ST" 2>&1; else arch -x86_64 "$EXE" "${FA[@]}" > "$ST" 2>&1; fi
    RC=$?
    note "[$R] facetest rc=$RC $(grep -E 'PASSED|FAILED' "$ST" | tail -n 1)"
    grep -E '^(FAIL|SKIP|E-)' "$ST" | head -n 20 | while IFS= read -r l; do note "[$R]   $l"; done
    if [ $RC -ne 0 ]; then tail -n 40 "$ST" >> "$RAW"; fail "E-BUILD-13" "face self-test failed ($R)"; fi
  done
  # PhotoLab: the kept-open FTP connection, against a local test server when CI started one.
  if [ -n "${PHOTOLAB_FTP_TEST:-}" ]; then
    ST="$BUILD/ftptest.txt"
    "$EXE" --ftptest "$PHOTOLAB_FTP_TEST" > "$ST" 2>&1
    RC=$?
    note "ftptest rc=$RC $(grep -E 'PASSED|FAILED' "$ST" | tail -n 1)"
    grep -E '^(FAIL|E-)' "$ST" | head -n 20 | while IFS= read -r l; do note "  $l"; done
    if [ $RC -ne 0 ]; then tail -n 60 "$ST" >> "$RAW"; fail "E-BUILD-12" "FTP self-test failed"; fi
  fi
fi

# ---- Plugins inside the app (alpha.67) -------------------------------------------------------
# PhotoLab brings every installed plugin to its own version at launch (PluginStore.updateFromApp), so
# the plugins travel inside the app too; the app is signed again afterwards.
if [ -d "$BUILD/Plugins" ] && [ -n "$(ls "$BUILD/Plugins")" ]; then
  rm -rf "$APP/Contents/Resources/Plugins"
  cp -R "$BUILD/Plugins" "$APP/Contents/Resources/Plugins"
  if codesign --force --sign - "$APP" >> "$RAW" 2>&1 && codesign --verify --strict "$APP" >> "$RAW" 2>&1; then
    note "plugins inside the app: $(ls "$APP/Contents/Resources/Plugins" | tr '\n' ' ')- app signed again, verified"
    # every plugin inside the app carries this release's version (what installed copies are updated to)
    for PI in "$APP/Contents/Resources/Plugins"/*.photolabplugin/Contents/Resources/plugin.json; do
      grep -q "\"version\": *\"$VERSION\"" "$PI" || fail "E-BUILD-18" "a plugin inside the app is not version $VERSION"
    done
  else
    fail "E-BUILD-5" "codesign failed on the app bundle after adding the plugins"
  fi
fi

# ---- Disk image ----------------------------------------------------------------------------
if [ "$WITH_DMG" = 1 ]; then
  STAGE="$BUILD/dmg-stage"; rm -rf "$STAGE"; mkdir -p "$STAGE"
  cp -R "$APP" "$STAGE/"
  ln -s /Applications "$STAGE/Applications"
  # alpha.53: the plugins, to add on the Macs that need them (PhotoLab > Plugins > Add Plugin).
  if [ -d "$BUILD/Plugins" ] && [ -n "$(ls "$BUILD/Plugins")" ]; then cp -R "$BUILD/Plugins" "$STAGE/Plugins"; fi
  DMG="$BUILD/PhotoLab.dmg"; rm -f "$DMG"
  if hdiutil create -volname "PhotoLab" -srcfolder "$STAGE" -ov -format UDZO "$DMG" >> "$RAW" 2>&1; then
    note "disk image: build/PhotoLab.dmg ($(du -h "$DMG" | cut -f1))"
  else
    fail "E-BUILD-6" "hdiutil could not create the disk image (build/PhotoLab.app is still usable)"
  fi
fi

# ---- Update file (alpha.108) --------------------------------------------------------------
# PhotoLab-<version>.zip: the app alone (its plugins inside), for Settings > Updates - dropped as it is in
# the update folder's PhotoLabApp folder. Only the legacy build: it runs on every Mac of the lab.
if [ "$PROFILE_NAME" = legacy ] && [ "$WITH_DMG" = 1 ]; then
  UZIP="$BUILD/PhotoLab-$VERSION.zip"; rm -f "$BUILD"/PhotoLab-*.zip
  if ditto -c -k --sequesterRsrc --keepParent "$APP" "$UZIP" >> "$RAW" 2>&1; then
    note "update file: build/PhotoLab-$VERSION.zip ($(du -h "$UZIP" | cut -f1))"
    # What the Updater checks on every Mac: unpacked with ditto, the app's signature verifies.
    UCHK="$BUILD/update-check"; rm -rf "$UCHK"; mkdir -p "$UCHK"
    if ditto -x -k "$UZIP" "$UCHK" >> "$RAW" 2>&1 && codesign --verify --strict "$UCHK/PhotoLab.app" >> "$RAW" 2>&1 \
       && [ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$UCHK/PhotoLab.app/Contents/Info.plist")" = "$VERSION" ]; then
      note "update file: unpacks, signature verifies, version $VERSION"
    else
      fail "E-BUILD-21" "the update file does not unpack to a verified PhotoLab.app of version $VERSION"
    fi
    rm -rf "$UCHK"
  else
    fail "E-BUILD-20" "ditto could not make the update file"
  fi
fi

note "DONE"
