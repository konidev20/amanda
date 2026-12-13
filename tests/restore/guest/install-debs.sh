#!/usr/bin/env bash
# Install the exact package build and record evidence in a disposable Debian runtime.
set -euo pipefail
export LC_ALL=C DEBIAN_FRONTEND=noninteractive PATH=/usr/sbin:/usr/bin:/sbin:/bin
if [[ $# != 4 || $EUID != 0 || ( $1 != fresh && $1 != upgrade ) ]]; then
    echo "Usage in Debian 13: sudo $0 {fresh|upgrade} DEB_DIRECTORY GIT_SHA ARCH" >&2
    exit 2
fi
mode=$1
artifacts=$(realpath "$2")
revision=$3
arch=$4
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
runtime=(amanda-common amanda-client amanda-server)
names=("${runtime[@]}" amanda-inetd-migration)
[[ ${#debs[@]} == ${#names[@]} ]] || { echo "Expected the three runtime packages and amanda-inetd-migration" >&2; exit 1; }
# Compare the complete transfer, including the exact filenames and count.
diff -u <(sort SHA256SUMS) <(sha256sum -- "${debs[@]}" | sort)

declare -A versions
files=$(mktemp -d)
trap 'rm -rf -- "$files"' EXIT
for deb in "${debs[@]}"; do
    package=$(dpkg-deb -f "$deb" Package)
    case "$package" in amanda-common|amanda-client|amanda-server|amanda-inetd-migration) ;; *) echo "Unexpected package: $package" >&2; exit 1;; esac
    [[ -z ${versions[$package]:-} && $(dpkg-deb -f "$deb" Architecture) == "$arch" ]]
    [[ $(dpkg-deb -f "$deb" X-Amanda-Source-Revision) == "$revision" ]]
    versions[$package]=$(dpkg-deb -f "$deb" Version)
    dpkg-deb -x "$deb" "$files/$package"
done
declare -A previous
if [[ $mode == upgrade ]]; then : > "$evidence/baseline.tsv"; fi
for package in "${names[@]}"; do
    [[ -n ${versions[$package]:-} && ${versions[$package]} == "${versions[amanda-common]}" ]]
    status=$(dpkg-query -W -f='${db:Status-Status}' "$package" 2>/dev/null || true)
    if [[ $mode == fresh ]]; then
        if [[ $status == installed ]]; then
            echo "Unexpected preinstalled package $package." >&2
            exit 1
        fi
    elif [[ $package == amanda-inetd-migration ]]; then
        # The disabled-listener scenario installs the helper before the site edit.
        if [[ $status == installed ]]; then
            identity=$(dpkg-query -W -f='${Version} ${Architecture} ${X-Amanda-Source-Revision}' "$package")
            [[ $identity == "${versions[$package]} $arch $revision" ]]
        fi
    else
        [[ $status == installed ]] || { echo "Missing configured Debian package: $package" >&2; exit 1; }
        previous[$package]=$(dpkg-query -W -f='${Version}' "$package")
        build=$(dpkg-query -W -f='${source:Package} ${Architecture} ${X-Amanda-Source-Revision}' "$package")
        [[ $build == "amanda $arch " ]] || { echo "Unexpected baseline identity for $package: $build" >&2; exit 1; }
        dpkg --compare-versions "${previous[$package]}" lt "${versions[$package]}" || {
            echo "$package ${previous[$package]} must precede ${versions[$package]}" >&2; exit 1;
        }
        printf '%s\t%s\t%s\n' "$package" "${previous[$package]}" "$arch" >> "$evidence/baseline.tsv"
    fi
done

apt-get -q -o Acquire::Retries=3 update
# python3 runs the manifest comparison. The .debs declare Amanda's runtime dependencies.
args=(-qy --no-remove --no-install-recommends)
if [[ $mode == upgrade ]]; then
    args+=(-o Dpkg::Options::=--force-confold)
    # Keep the normal dpkg log and capture just this transaction, including on failure.
    log=/var/log/dpkg.log
    offset=$(stat -c %s "$log")
fi
rc=0
apt-get "${args[@]}" install python3 ./*.deb || rc=$?
if [[ $mode == upgrade ]]; then
    tail -c "+$((offset + 1))" "$log" > "$evidence/transaction.log"
fi
(( rc == 0 )) || exit "$rc"

if [[ $mode == upgrade ]]; then
    for package in "${runtime[@]}"; do
        # Require exactly one replacement from the recorded Debian version, with no reinstall or removal.
        awk -v pkg="$package:$arch" -v old="${previous[$package]}" -v new="${versions[$package]}" '
            $4 == pkg && $3 == "upgrade" { count++; if ($5 != old || $6 != new) bad=1 }
            $4 == pkg && ($3 == "install" || $3 == "remove" || $3 == "purge") { bad=1 }
            END { exit (count != 1 || bad) }
        ' "$evidence/transaction.log" || { echo "No clean upgrade of $package in dpkg log" >&2; exit 1; }
    done
fi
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
        internal=$(dpkg-query -L "${runtime[@]}" | awk -v suffix="$suffix" '$0 ~ "^/usr/lib" && $0 ~ (suffix "$") {print}')
        verify_executable "$internal"
    done
} > "$evidence/executables.tsv"
