#!/usr/bin/env bash
# Install one fork build and test it in a fresh Debian runtime.
set -euo pipefail
export LC_ALL=C DEBIAN_FRONTEND=noninteractive PATH=/usr/sbin:/usr/bin:/sbin:/bin
if [[ $# != 3 || $EUID != 0 ]]; then
    echo "Usage in a fresh Debian 13 runtime: sudo $0 DEB_DIRECTORY GIT_SHA ARCH" >&2
    exit 2
fi
artifacts=$(realpath "$1")
revision=$2
arch=$3
harness=$(dirname "$(realpath "$0")")/guest
. /etc/os-release
[[ $ID == debian && $VERSION_ID == 13 && $(dpkg --print-architecture) == "$arch" ]]
[[ $revision =~ ^[a-f0-9]{40}$ && $(cat "$artifacts/revision.txt") == "$revision" ]]

lab=/var/lib/amanda-revival
evidence=$lab/package-verification
install -d -m 0755 "$evidence"
cp "$artifacts"/{revision.txt,SHA256SUMS} "$evidence/"
cd "$artifacts"
shopt -s nullglob
debs=(*.deb)
[[ ${#debs[@]} == 3 ]] || { echo "Expected three local Amanda packages" >&2; exit 1; }
# Compare the complete transfer, including the exact filenames and count.
diff -u <(sort SHA256SUMS) <(sha256sum -- "${debs[@]}" | sort)

names=(amanda-common amanda-client amanda-server)
declare -A versions
files=$(mktemp -d)
trap 'rm -rf -- "$files"' EXIT
for deb in "${debs[@]}"; do
    package=$(dpkg-deb -f "$deb" Package)
    case "$package" in amanda-common|amanda-client|amanda-server) ;; *) echo "Unexpected package: $package" >&2; exit 1;; esac
    [[ -z ${versions[$package]:-} && $(dpkg-deb -f "$deb" Architecture) == "$arch" ]]
    [[ $(dpkg-deb -f "$deb" X-Amanda-Source-Revision) == "$revision" ]]
    versions[$package]=$(dpkg-deb -f "$deb" Version)
    dpkg-deb -x "$deb" "$files/$package"
done
for package in "${names[@]}"; do
    [[ -n ${versions[$package]:-} && ${versions[$package]} == "${versions[amanda-common]}" ]]
    if [[ $(dpkg-query -W -f='${db:Status-Status}' "$package" 2>/dev/null || true) == installed ]]; then
        echo "Use a clean runtime. Found installed package $package." >&2
        exit 1
    fi
done

apt-get -q -o Acquire::Retries=3 update
# python3 runs the manifest comparison. The .debs declare Amanda's runtime dependencies.
apt-get -qy --no-remove --no-install-recommends install python3 ./*.deb
for package in "${names[@]}"; do
    actual=$(dpkg-query -W -f='${db:Status-Status}\t${Version}\t${Architecture}\t${X-Amanda-Source-Revision}' "$package")
    expected=$(printf 'installed\t%s\t%s\t%s' "${versions[$package]}" "$arch" "$revision")
    [[ $actual == "$expected" ]] || { echo "Installed $package identity differs: $actual" >&2; exit 1; }
    printf '%s\t%s\n' "$package" "$actual"
done > "$evidence/packages.tsv"

verify_executable() {
    local path owner recorded
    path=$(realpath -e "$1")
    [[ -x $path && -f $path ]]
    owner=$(dpkg-query -S "$path")
    owner=${owner%%:*}
    case "$owner" in amanda-common|amanda-client|amanda-server) ;; *) echo "Unexpected owner for $path: $owner" >&2; return 1;; esac
    recorded="$files/$owner$path"
    [[ -f $recorded && ! -L $recorded ]]
    cmp -- "$recorded" "$path"
    printf '%s\t%s\t%s\n' "$owner" "$path" "$(sha256sum "$path" | cut -d' ' -f1)"
}

{
    for cmd in amadmin amlabel amtape amcheck amdump amcheckdump amfetchdump; do
        verify_executable "$(command -v "$cmd")"
    done
    # The client and daemon are internal executables outside PATH.
    for suffix in /application/amgtar /amandad; do
        internal=$(dpkg-query -L "${names[@]}" | awk -v suffix="$suffix" '$0 ~ "^/usr/lib" && $0 ~ (suffix "$") {print}')
        verify_executable "$internal"
    done
} > "$evidence/executables.tsv"

AMANDA_SOURCE_SHA="$revision" "$harness/sanity.sh" packaged
