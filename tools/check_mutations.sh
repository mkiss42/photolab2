#!/bin/bash
# Safety gate: only three files may call APIs that change files on disk.
#   Sources/Core/FileOperations.swift  - user files (rename, new folder, trash, move, copy)
#   Sources/Core/AppFiles.swift        - Find's own logs/themes/temp files, guarded to Find's folders
#   Sources/Darwin/DarwinPlatform.swift - the macOS primitives FileOperations uses
# Any other source file using one of these APIs fails the build.
cd "$(dirname "$0")/.."
PATTERN='removeItem|moveItem|copyItem|trashItem|replaceItem|createDirectory|createFile|setAttributes|createSymbolicLink|linkItem|write\(to:|write\(toFile:|writeToFile|writeToURL|FileHandle\(forWriting|FileHandle\(forUpdating|[^a-zA-Z_.]mkdir\(|[^a-zA-Z_.]rmdir\(|[^a-zA-Z_.]unlink\(|[^a-zA-Z_.]rename\(|renamex_np|renameat|[^a-zA-Z_.]chmod\(|[^a-zA-Z_.]chown\(|[^a-zA-Z_.]truncate\(|\.platform\.|exclusiveRename\(|moveToTrash\(|fopen\(|[^a-zA-Z_]open\([^)]*O_(WRONLY|RDWR|CREAT)|NSFileHandle|recycle\(|setResourceValue|setxattr|removexattr'
ALLOWED='Sources/Core/FileOperations.swift Sources/Core/AppFiles.swift Sources/Darwin/DarwinPlatform.swift'
BAD=0
for f in $(find Sources -name '*.swift' | sort); do
  skip=0
  for a in $ALLOWED; do [ "$f" = "$a" ] && skip=1; done
  [ $skip = 1 ] && continue
  # ignore comment lines
  hits=$(grep -nE "$PATTERN" "$f" | grep -vE '^[0-9]+:\s*//' || true)
  if [ -n "$hits" ]; then
    echo "E-GUARD-2 file-changing API used outside the allowed files: $f"
    echo "$hits" | sed 's/^/E-GUARD-2 line /'
    BAD=1
  fi
done
# SQLite (agreed 2026-11-29, user + Justin; was "read-only everywhere" since 1.0.0-alpha.22):
#   - the Archives' databases (Find Anything's indexes) stay read-only: no write-capable open in any
#     Archive*.swift file (an in-memory database for the self-test's fixture is fine);
#   - PhotoLab's own databases may be written, but are only opened through
#     AppFiles.openOwnDatabase, which refuses any path outside PhotoLab's own folders.
SQLPAT='SQLITE_OPEN_READWRITE|SQLITE_OPEN_CREATE|sqlite3_open16|sqlite3_open\('
ARCHHITS=$(grep -nE "$SQLPAT" $(find Sources -name 'Archive*.swift' | sort) /dev/null \
  | grep -vE ':[0-9]+:\s*//' | grep -vE 'sqlite3_open\(":memory:"' || true)
if [ -n "$ARCHHITS" ]; then
  echo "E-GUARD-3 the Archives' SQLite databases may only be opened read-only (or in memory):"
  echo "$ARCHHITS" | sed 's/^/E-GUARD-3 /'
  BAD=1
fi
OWNHITS=$(grep -nE "$SQLPAT" $(find Sources -name '*.swift' ! -name 'Archive*.swift' ! -path 'Sources/Core/AppFiles.swift' | sort) /dev/null \
  | grep -vE ':[0-9]+:\s*//' || true)
if [ -n "$OWNHITS" ]; then
  echo "E-GUARD-4 a writable SQLite database is opened only through AppFiles.openOwnDatabase:"
  echo "$OWNHITS" | sed 's/^/E-GUARD-4 /'
  BAD=1
fi
if [ $BAD = 0 ]; then echo "GUARD OK only FileOperations, AppFiles and DarwinPlatform change files; Archives SQLite read-only; own SQLite only via AppFiles"; fi
exit $BAD
