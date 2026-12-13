#!/usr/bin/env bash
# Build the committed fork sources in a private tree on a disposable Debian 13 builder.
set -euo pipefail
if [[ $# != 2 || $EUID == 0 ]]; then
    echo "Usage: EXPECTED_SHA=... EXPECTED_ARCH=... $0 CHECKOUT EMPTY_OUTPUT_DIR (as a user with sudo)" >&2
    exit 2
fi
. /etc/os-release
[[ $ID == debian && $VERSION_ID == 13 && $(dpkg --print-architecture) == "${EXPECTED_ARCH:?}" ]]
checkout=$(realpath "$1")
revision=$(git -C "$checkout" rev-parse --verify HEAD)
[[ $revision == "${EXPECTED_SHA:?}" && $(git -C "$checkout" rev-parse --is-shallow-repository) == false ]] || {
    echo "Expected a full clone at $EXPECTED_SHA" >&2
    exit 2
}
mkdir -p "$2"
out=$(realpath "$2")
[[ -z $(find "$out" -mindepth 1 -print -quit) ]] || { echo "Expected empty output: $out" >&2; exit 2; }
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
git init -q "$scratch/src"
git -C "$scratch/src" fetch -q --tags "$checkout" "$revision"
git -C "$scratch/src" checkout -q --detach "$revision"
cd "$scratch/src"
cp -a packaging/deb/trixie debian

# Apt reads Build-Depends from this checkout's debian/control.
sudo apt-get -q update
sudo env DEBIAN_FRONTEND=noninteractive apt-get -qy --no-install-recommends build-dep .
base=$(dpkg-parsechangelog -SVersion)
stamp=$(git show -s --format=%ct HEAD)
version="$base+git$(date -u -d "@$stamp" +%Y%m%d%H%M%S).${revision:0:12}"
sed -i "1s/([^)]*)/($version)/" debian/changelog
export DEB_BUILD_OPTIONS="parallel=2"
dpkg-buildpackage -b -us -uc

# Publish the runtime packages and their matching migration helper. Debug symbols and build metadata
# emitted by dpkg-buildpackage are separate artifacts.
for name in amanda-inetd-migration amanda-common amanda-client amanda-server; do
    files=("$scratch/${name}_"*"_${EXPECTED_ARCH}.deb")
    [[ ${#files[@]} == 1 && -f ${files[0]} ]]
    deb=${files[0]}
    [[ $(dpkg-deb -f "$deb" Package) == "$name" ]]
    [[ $(dpkg-deb -f "$deb" Architecture) == "$EXPECTED_ARCH" ]]
    [[ $(dpkg-deb -f "$deb" Version) == "$version" ]]
    [[ $(dpkg-deb -f "$deb" X-Amanda-Source-Revision) == "$revision" ]]
    install -m 0644 "$deb" "$out/"
done
cd "$out"
sha256sum -- *.deb > SHA256SUMS
printf '%s\n' "$revision" > revision.txt
