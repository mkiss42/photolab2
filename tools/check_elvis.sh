#!/bin/bash
# Elvis gate (1.0.0-alpha.134, PLAN.md Decision Log 2026-12-08 "Elvis"):
#   - only Sources/Core/ElvisClient.swift may name an Elvis service or API address. (ElvisSelfTest.swift reads
#     them back from its stand-in Elvis, which sends nothing. The Approved and File Router plugins keep their
#     own clients until they are moved onto PhotoLab's - they are separate programs, not checked here.)
#   - the client's list of services is exactly the read-only one. Widening it is the user's decision: change
#     this script in the same commit, with a Decision Log entry.
#   - alpha.141 (user, Decision Log 2026-12-08 "Elvis transfers"): plus exactly three services that add to Elvis -
#     create, createFolder, createRelation - each sent only by its own function, never by `call`. Nothing that
#     updates, moves, renames, copies, removes, checks out, versions or restores.
# Never weaken this script to make a build pass.
cd "$(dirname "$0")/.."
PATTERN='/services/|apilogin|/api/asset|/api/archive|services/remove|services/update|services/move|services/copy|services/create'
ALLOWED='Sources/Core/ElvisClient.swift Sources/Core/ElvisSelfTest.swift'
BAD=0
for f in $(find Sources -name '*.swift' ! -path 'Sources/Plugins/*' ! -path 'Sources/PluginKit/*' | sort); do
  skip=0
  for a in $ALLOWED; do [ "$f" = "$a" ] && skip=1; done
  [ $skip = 1 ] && continue
  hits=$(grep -nE "$PATTERN" "$f" | grep -vE '^[0-9]+:\s*//' || true)
  if [ -n "$hits" ]; then
    echo "E-GUARD-5 an Elvis service is named outside Sources/Core/ElvisClient.swift: $f"
    echo "$hits" | sed 's/^/E-GUARD-5 line /'
    BAD=1
  fi
done
C=Sources/Core/ElvisClient.swift
if ! grep -qF 'static let allowedServices: Set<String> = ["apilogin", "logout", "profile", "search", "browse"]' "$C"; then
  echo "E-GUARD-6 ElvisClient's services are not exactly apilogin, logout, profile, search, browse"
  BAD=1
fi
if ! grep -qF 'static let postServices: Set<String> = ["apilogin", "logout"]' "$C"; then
  echo "E-GUARD-6 ElvisClient may POST only to apilogin and logout"
  BAD=1
fi
if ! grep -qF 'static let writeServices: Set<String> = ["create", "createFolder", "createRelation"]' "$C"; then
  echo "E-GUARD-6 ElvisClient's write services are not exactly create, createFolder, createRelation"
  BAD=1
fi
if ! grep -qF 'static let refusedWriteParams: Set<String> = ["filereplacepolicy", "folderreplacepolicy", "overwrite", "async", "id", "autorename"]' "$C"; then
  echo "E-GUARD-6 ElvisClient no longer refuses replace policies, overwrite, async, id and autoRename in writes"
  BAD=1
fi
# Requests are built only in call, picture, write, createAsset and downloadOriginal (each checks first).
N=$(grep -cE 'URLRequest\(url:' "$C")
if [ "$N" != 5 ]; then
  echo "E-GUARD-7 ElvisClient builds requests in $N places (expected 5: call, picture, write, createAsset, downloadOriginal)"
  BAD=1
fi
# No other Elvis address than /services/... and the originals' /file/ (renditions come from search hits).
if grep -nE '"/api/|/api/asset|services/(remove|update|move|copy|checkout|checkin|undocheckout|removeRelation|promote|zip)' "$C" | grep -vE '^[0-9]+:\s*//' | grep -q .; then
  echo "E-GUARD-7 ElvisClient names an Elvis address that changes or removes assets"
  BAD=1
fi
if [ $BAD = 0 ]; then echo "GUARD OK only ElvisClient talks to Elvis; read services, and only create / createFolder / createRelation to add"; fi
exit $BAD
