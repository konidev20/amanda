#!/usr/bin/env bash
# Vagrant runs this as the login account, which owns the writable Git clone.
set -euo pipefail
expected=$1
arch=$2
. /etc/os-release
if [[ $ID != debian || $VERSION_ID != 13 || $(dpkg --print-architecture) != "$arch" ]]; then
    echo "Expected a Debian 13 $arch source VM" >&2
    exit 1
fi
if ! command -v git >/dev/null; then
    sudo apt-get -q update
    sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends git
fi
bundle=/tmp/amanda-revival-input/source.bundle
repo=$(mktemp -d /var/tmp/amanda-restore-src.XXXXXXXX)
# Fetch explicitly: bundle HEAD may name a detached commit without a branch.
git -C "$repo" init -q
git -C "$repo" fetch -q --tags "$bundle" HEAD
git -C "$repo" checkout -q --detach FETCH_HEAD
actual=$(git -C "$repo" rev-parse HEAD)
if [[ "$actual" != "$expected" ]]; then
    echo "Bundle checkout $actual differs from requested commit $expected" >&2
    exit 1
fi
echo "Testing commit $actual from $repo"
if [[ ${3:-source} == package-builder ]]; then
    export EXPECTED_SHA="$expected" EXPECTED_ARCH="$arch"
    exec "$repo/tests/restore/build-debs.sh" "$repo" /var/tmp/amanda-debs
fi
exec "$repo/tests/restore/build-and-test.sh" "$repo"
