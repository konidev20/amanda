#!/bin/bash
set -Eeuo pipefail
export LC_ALL=C DEBIAN_FRONTEND=noninteractive
. /etc/os-release
arch=$(dpkg --print-architecture)
if [[ "$ID" != "$1" || "$VERSION_ID" != "$2" || "$arch" != "$3" ]]; then
    echo "Guest identity mismatch. Expected $1 $2 $3, found $ID $VERSION_ID $arch" >&2
    exit 1
fi
mode=$4
input=/tmp/amanda-revival-input
lab=/var/lib/amanda-revival
install -d -m 0755 "$lab" /usr/local/lib/amanda-revival
install -m 0755 "$input/guest/"*.sh "$input/guest/manifest.py" /usr/local/lib/amanda-revival/
apt-get -o Acquire::Retries=3 update
packages=(amanda-common amanda-server amanda-client)
if [[ "$mode" = candidate ]]; then
    runtime_debs=()
    migration=
    declare -A seen
    : > "$lab/artifacts.sha256.new"
    for deb in "$input"/debs/*.deb; do
        name=$(dpkg-deb -f "$deb" Package)
        ver=$(dpkg-deb -f "$deb" Version)
        pkg_arch=$(dpkg-deb -f "$deb" Architecture)
        case "$name" in
            amanda-server|amanda-client|amanda-common) runtime_debs+=("$deb") ;;
            amanda-inetd-migration) migration=$deb; packages+=("$name") ;;
            *) echo "Unexpected package $name" >&2; exit 1 ;;
        esac
        [[ -z "${seen[$name]:-}" && ( "$pkg_arch" = "$arch" || "$pkg_arch" = all ) ]] || { echo "Duplicate or wrong architecture for $name" >&2; exit 1; }
        seen[$name]=$ver
        printf '%s  %s %s %s\n' "$(sha256sum "$deb" | cut -d' ' -f1)" "$name" "$ver" "$pkg_arch" >> "$lab/artifacts.sha256.new"
    done
    for name in "${packages[@]}"; do [[ -n "${seen[$name]:-}" ]] || { echo "Missing $name" >&2; exit 1; }; done
    apt-get install -y --no-install-recommends python3 tar diffutils libencode-locale-perl
    # Unpack these exact files even if a distribution package has the same version.
    # Satisfy the fork's Pre-Depends before unpacking the common package.
    if [[ -n $migration ]]; then apt-get install -y --no-install-recommends "$migration"; fi
    dpkg --unpack "${runtime_debs[@]}"
    apt-get -y --no-remove --fix-broken install
    dpkg --configure -a
    for name in "${packages[@]}"; do
        [[ "$(dpkg-query -W -f='${db:Status-Abbrev} ${Version}' "$name")" = "ii  ${seen[$name]}" ]]
    done
    mv "$lab/artifacts.sha256.new" "$lab/artifacts.sha256"
else
    # A repurposed guest may still contain local packages with higher versions.
    # Use a fresh VM for distro vs candidate comparisons.
    if [[ -e "$lab/artifacts.sha256" ]]; then echo "Use a fresh VM for a distro run after a candidate run" >&2; exit 1; fi
    apt-get install -y --no-install-recommends python3 tar diffutils libencode-locale-perl "${packages[@]}"
fi
/usr/local/lib/amanda-revival/sanity.sh "$mode"
