#!/bin/bash
# Write only the original Amanda catalog, labeled vtapes, reference manifests
# and package identity. No source tree or fetched tar archives enter the capture.
set -euo pipefail
cd /var/lib/amanda-revival
run=$(basename "$(readlink -f latest)")
[[ "$run" =~ ^run-[[:alnum:]]{8}$ && "$(cat "$run/evidence/result")" = PASS ]]
{
    printf '%s\0' "$run/config-name" "$run/state/tapelist" "$run/evidence/environment.txt" "$run"/evidence/level{0,1}.expected.json
    find "$run/log" -maxdepth 1 -type f -name 'log.*' -print0
    find "$run/tapes/slot1" "$run/tapes/slot2" -type f -print0
} | tar --null -czf - -T -
