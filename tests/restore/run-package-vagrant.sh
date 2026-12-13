#!/usr/bin/env bash
# Build .debs from committed HEAD and restore with them in a separate VM.
set -euo pipefail
cd "$(dirname "$0")"
mode=fresh
entry=install-and-test-debs.sh
prefix=package
if [[ $# == 1 && $1 == --upgrade ]]; then
    mode=upgrade
    entry=upgrade-and-test-debs.sh
    prefix=package-upgrade
elif [[ $# == 1 && $1 == --inetd-upgrade ]]; then
    mode=inetd
    prefix=inetd-upgrade
elif [[ $# != 0 ]]; then
    echo "Usage: $0 [--upgrade|--inetd-upgrade]" >&2
    exit 2
fi
case "${AMANDA_ARCH:-$(uname -m)}" in
    arm64|aarch64) export AMANDA_ARCH=arm64 ;;
    amd64|x86_64) export AMANDA_ARCH=amd64 ;;
    *) echo "Use an amd64 or arm64 host and matching Vagrant box" >&2; exit 2 ;;
esac
if [[ $(git rev-parse --is-shallow-repository) == true ]]; then
    echo "Use a full checkout with tags for Amanda's build version calculation." >&2
    exit 2
fi
mkdir -p results
out=$(mktemp -d "$PWD/results/$prefix-$(date -u +%Y%m%dT%H%M%SZ)-XXXXXXXX")
echo "Host packages and evidence: $out"
tmp=$(mktemp -d)
# A private per-run machine index guarantees a fresh runtime and confines cleanup.
export VAGRANT_DOTFILE_PATH="$tmp/.vagrant"
provider=${VAGRANT_DEFAULT_PROVIDER:-virtualbox}
cleanup() {
    local rc=$? failed=0
    trap - EXIT
    for vm in package-reader package-peer package-builder; do
        if [[ -f "$VAGRANT_DOTFILE_PATH/machines/$vm/$provider/id" ]]; then
            vagrant destroy -f "$vm" || failed=1
        fi
    done
    if [[ $failed == 1 ]]; then
        echo "Cleanup failed. Machine state is in $VAGRANT_DOTFILE_PATH" >&2
        exit 1
    fi
    rm -rf "$tmp"
    exit "$rc"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
export AMANDA_SOURCE_BUNDLE="$tmp/source.bundle"
git bundle create "$AMANDA_SOURCE_BUNDLE" HEAD --tags
AMANDA_SOURCE_SHA=$(git bundle list-heads "$AMANDA_SOURCE_BUNDLE" HEAD | cut -d' ' -f1)
export AMANDA_SOURCE_SHA
root=$(git rev-parse --show-toplevel)
if [[ $mode == inetd ]]; then
    [[ $provider == virtualbox ]] || { echo "The inetd drill uses a private VirtualBox network." >&2; exit 2; }
    export AMANDA_INETD_NETWORK="amanda-inetd-${tmp##*/}"
    git -C "$root" archive -o "$tmp/harness.tar" "$AMANDA_SOURCE_SHA" \
        tests/restore/guest/{install-debs.sh,inetd-upgrade-state.sh,inetd-peer.sh,verify-remote.py}
else
    git -C "$root" archive -o "$tmp/harness.tar" "$AMANDA_SOURCE_SHA" \
        "tests/restore/$entry" tests/restore/guest/{install-debs.sh,sanity.sh,manifest.py}
fi
echo "Testing $mode install of $AMANDA_SOURCE_SHA on Debian 13 $AMANDA_ARCH"

vagrant up package-builder --provider="$provider" --provision 2>&1 | tee "$out/build.log"
vagrant ssh package-builder -c 'tar -C /var/tmp/amanda-debs -cf - .' > "$tmp/debs.tar"
mkdir "$out/debs"
tar -xf "$tmp/debs.tar" -C "$out/debs"
vagrant halt package-builder

if [[ $mode == inetd ]]; then
    ./inetd-vagrant.sh "$tmp" "$out"
    echo "PASS. Packages and remote inetd evidence are in $out"
    exit 0
fi

vagrant up package-reader --provider="$provider" --no-provision
vagrant upload "$tmp/debs.tar" /tmp/amanda-debs.tar package-reader
vagrant upload "$tmp/harness.tar" /tmp/amanda-harness.tar package-reader
restore_status=0
vagrant ssh package-reader -c "
    set -eu
    cd /var/tmp
    mkdir amanda-debs
    tar -xf /tmp/amanda-debs.tar -C amanda-debs
    tar -xf /tmp/amanda-harness.tar
    sudo tests/restore/$entry amanda-debs $AMANDA_SOURCE_SHA $AMANDA_ARCH" \
    2>&1 | tee "$out/restore.log" || restore_status=$?
evidence_paths=(package-verification latest/evidence)
if [[ $mode == upgrade ]]; then
    evidence_paths+=(upgrade)
else
    evidence_paths+=(latest/log)
fi
if ! vagrant ssh package-reader -c "sudo tar -C /var/lib/amanda-revival -czf - ${evidence_paths[*]}" > "$out/evidence.tar.gz"; then
    echo "Could not collect all recovery evidence; inspect $out/restore.log" >&2
    [[ $restore_status != 0 ]] || exit 1
fi
[[ $restore_status == 0 ]] || exit "$restore_status"
tar -xzOf "$out/evidence.tar.gz" latest/evidence/result | grep -qx PASS
if [[ $mode == upgrade ]]; then
    tar -xzOf "$out/evidence.tar.gz" upgrade/result | grep -qx PASS
    tar -xzOf "$out/evidence.tar.gz" package-verification/revision.txt | grep -Fxq "$AMANDA_SOURCE_SHA"
else
    tar -xzOf "$out/evidence.tar.gz" latest/evidence/environment.txt | grep -Fxq "source_rev=$AMANDA_SOURCE_SHA"
fi
echo "PASS. Packages and recovery evidence are in $out"
