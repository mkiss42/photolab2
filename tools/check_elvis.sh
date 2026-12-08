#!/bin/bash
# Elvis gate (1.0.0-alpha.134, PLAN.md Decision Log 2026-12-08 "Elvis"):
#   - only Sources/Core/ElvisClient.swift may name an Elvis service or API address. (ElvisSelfTest.swift reads
#     them back from its stand-in Elvis, which sends nothing. The Approved and File Router plugins keep their
#     own clients until they are moved onto PhotoLab's - they are separate programs, not checked here.)
#   - the client's list of services is exactly the read-only one. Widening it is the user's decision: change
#     this script in the same commit, with a Decision Log entry.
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
# No request may be built anywhere but `call` and `picture` (each checks the list or the picture address first).
N=$(grep -cE 'URLRequest\(url:' "$C")
if [ "$N" != 2 ]; then
  echo "E-GUARD-7 ElvisClient builds requests in $N places (expected 2: call and picture)"
  BAD=1
fi
if [ $BAD = 0 ]; then echo "GUARD OK only ElvisClient talks to Elvis, read-only services only"; fi
exit $BAD
