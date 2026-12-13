#!/usr/bin/env bash
# Run the source gate by default; specify distro names for reference runs.
set -euo pipefail
cd "$(dirname "$0")"
if [[ $# = 0 ]]; then set -- source; fi
for vm in "$@"; do
    case "$vm" in
        source|debian13|debian12|ubuntu2404) ;;
        *) echo "Usage: $0 [source|debian13|debian12|ubuntu2404 ...]" >&2; exit 2 ;;
    esac
done
mkdir -p results
out=$(mktemp -d "results/$(date -u +%Y%m%dT%H%M%SZ)-XXXXXXXX")
echo "Host evidence: $PWD/$out"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
if [[ " $* " == *" source "* ]]; then
    if [[ $(git rev-parse --is-shallow-repository) == true ]]; then
        echo "Use a full checkout with tags for Amanda's build version calculation." >&2
        exit 2
    fi
    export AMANDA_SOURCE_BUNDLE="$tmp/source.bundle"
    git bundle create "$AMANDA_SOURCE_BUNDLE" HEAD --tags
    AMANDA_SOURCE_SHA=$(git bundle list-heads "$AMANDA_SOURCE_BUNDLE" HEAD | cut -d' ' -f1)
    export AMANDA_SOURCE_SHA
    echo "Source VM will build committed HEAD $AMANDA_SOURCE_SHA"
fi
failed=0
for vm in "$@"; do
    mkdir "$out/$vm"
    if vagrant up "$vm" --provider="${VAGRANT_DEFAULT_PROVIDER:-virtualbox}" --provision 2>&1 | tee "$out/$vm/provision.log"; then
        archive="$out/$vm/evidence.tar.gz"
        if vagrant ssh "$vm" -c 'sudo tar -C /var/lib/amanda-revival/latest -czf - evidence config-name' > "$archive" &&
           tar -xzOf "$archive" evidence/result | grep -qx PASS &&
           { [[ "$vm" != source ]] || tar -xzOf "$archive" evidence/environment.txt | grep -Fxq "source_rev=$AMANDA_SOURCE_SHA"; }; then
            printf '%s\tPASS\n' "$vm" | tee -a "$out/summary.tsv"
        else
            printf '%s\tEVIDENCE-ERROR\n' "$vm" | tee -a "$out/summary.tsv"
            failed=1
        fi
    else
        printf '%s\tFAIL\n' "$vm" | tee -a "$out/summary.tsv"
        failed=1
    fi
    if ! vagrant halt "$vm"; then failed=1; fi
done
exit "$failed"
