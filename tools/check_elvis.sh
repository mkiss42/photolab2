#!/bin/bash
# Elvis gate (1.0.0-alpha.134, PLAN.md Decision Log 2026-12-08 "Elvis"):
#   - only Sources/Core/ElvisClient.swift may name an Elvis service or API address. (ElvisSelfTest.swift reads
#     them back from its stand-in Elvis, which sends nothing.)
#   - alpha.167 (user, Decision Log 2026-12-13 "Plugins through PhotoLab's Elvis"): no plugin has Elvis access of its
#     own - no Elvis service, no CSRF token, no network session, no login kept in the Keychain (E-GUARD-9). Plugins
#     ask PhotoLab (host.elvis.*, Sources/App/ElvisPluginHost.swift). Turnover QC's tracking-board login (not Elvis)
#     is the one Keychain use allowed in a plugin.
#   - alpha.167 (user): plus exactly two services that change an asset - update (metadata fields checked against the
#     field definitions; a file only for File Router's Replace) and move (only an in-place suffix rename, refusing to
#     replace) - each sent only by its own function, after the asset is read fresh; and create's autoRename only for a
#     plugin's Keep Both. Still never a removal, never into another folder, never over another asset.
#   - the client's list of services is exactly the read-only one. Widening it is the user's decision: change
#     this script in the same commit, with a Decision Log entry.
#   - alpha.141 (user, Decision Log 2026-12-08 "Elvis transfers"): plus exactly three services that add to Elvis -
#     create, createFolder, createRelation - each sent only by its own function, never by `call`. Nothing that
#     updates, moves, renames, copies, removes, checks out, versions or restores.
#   - alpha.150 (user, Decision Log 2026-12-10 "Restores"): restores from tape go through the lab's archive service,
#     and only from Sources/Core/ArchiveService.swift - exactly GET /api/archive/restore and /api/archive/restoreList
#     (E-GUARD-8); a restore is only ever asked for on the user's click.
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
  if [ "$f" = "Sources/Core/ArchiveService.swift" ]; then
    hits=$(echo "$hits" | grep -vE '"/api/archive/restore"\)|"/api/archive/restoreList"\)' | grep -v '^$' || true)
  fi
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
if ! grep -qF 'static let changeServices: Set<String> = ["update", "move"]' "$C"; then
  echo "E-GUARD-6 ElvisClient's change services are not exactly update and move"
  BAD=1
fi
if ! grep -qF 'static let changeParams: [String: Set<String>] = ["update": ["id", "metadata"], "move": ["source", "target", "filereplacepolicy", "folderreplacepolicy"]]' "$C"; then
  echo "E-GUARD-6 ElvisClient's change parameters are not exactly update(id, metadata) and move(source, target, the two policies)"
  BAD=1
fi
if ! grep -qF 'if lk.hasSuffix("replacepolicy") && v != "THROW_EXCEPTION"' "$C"; then
  echo "E-GUARD-6 ElvisClient no longer refuses replace policies other than THROW_EXCEPTION"
  BAD=1
fi
if [ "$(grep -c 'allowAutoRename: autoRename' "$C")" != 2 ] || [ "$(grep -c 'allowAutoRename: true' "$C")" != 0 ]; then
  echo "E-GUARD-6 autoRename may be allowed only by createAsset's own Keep Both flag"
  BAD=1
fi
# Requests are built only in call, picture, write, sendFile and downloadOriginal (each checks first).
N=$(grep -cE 'URLRequest\(url:' "$C")
if [ "$N" != 5 ]; then
  echo "E-GUARD-7 ElvisClient builds requests in $N places (expected 5: call, picture, write, sendFile, downloadOriginal)"
  BAD=1
fi
# No other Elvis address than /services/... and the originals' /file/ (renditions come from search hits).
if grep -nE '"/api/|/api/asset|services/(remove|update|move|copy|checkout|checkin|undocheckout|removeRelation|promote|zip)' "$C" | grep -vE '^[0-9]+:\s*//' | grep -q .; then
  echo "E-GUARD-7 ElvisClient names an Elvis address that changes or removes assets"
  BAD=1
fi
# E-GUARD-8: the archive service's client names its two addresses once each, only GETs, nothing else of Elvis's
A=Sources/Core/ArchiveService.swift
if [ -f "$A" ]; then
  n=$(grep -vE '^\s*//' "$A" | grep -cE '/api/archive/')
  if [ "$n" != 2 ] || ! grep -qF '"/api/archive/restore")' "$A" || ! grep -qF '"/api/archive/restoreList")' "$A"; then
    echo "E-GUARD-8 ArchiveService.swift must name exactly /api/archive/restore and /api/archive/restoreList (found $n)"
    BAD=1
  fi
  if grep -nE 'httpMethod *= *"(POST|PUT|DELETE|PATCH)"' "$A" | grep -q .; then
    echo "E-GUARD-8 ArchiveService.swift sends something other than GET"
    BAD=1
  fi
fi
# E-GUARD-9 (alpha.167, user): plugins have no Elvis access of their own - they go through PhotoLab (host.elvis.*)
for f in $(find Sources/Plugins Sources/PluginKit -type f \( -name '*.swift' -o -name '*.js' -o -name '*.html' -o -name '*.py' \) | sort); do
  hits=$(grep -nE '/services/|apilogin|csrf|CSRF|URLSession|NSURLConnection|SecItem|kSecClass|import Security|/usr/bin/curl|/usr/bin/wget' "$f" | grep -vE '^[0-9]+:\s*//' || true)
  if [ "$f" = "Sources/Plugins/TurnoverQC/TurnoverDashboard.swift" ]; then
    hits=$(echo "$hits" | grep -vE 'SecItem|kSec|import Security' | grep -v '^$' || true)
  fi
  if [ -n "$hits" ]; then
    echo "E-GUARD-9 a plugin reaches a server or keeps a login itself (plugins ask PhotoLab: host.elvis.*): $f"
    echo "$hits" | sed 's/^/E-GUARD-9 line /'
    BAD=1
  fi
done
if [ $BAD = 0 ]; then echo "GUARD OK only ElvisClient talks to Elvis (plugins through PhotoLab); read services, create / createFolder / createRelation to add, update / move only as their own checked functions"; fi
exit $BAD
