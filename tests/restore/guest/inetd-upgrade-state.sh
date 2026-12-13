#!/usr/bin/env bash
# Two phases leave time for a separate Amanda server to probe the same client.
set -euo pipefail
export LC_ALL=C DEBIAN_FRONTEND=noninteractive PATH=/usr/sbin:/usr/bin:/sbin:/bin
if [[ $# != 6 || $EUID != 0 ]]; then
    echo "Usage: sudo $0 {prepare|upgrade} {enabled|disabled|off|absent} PEER_HOST DEB_DIRECTORY GIT_SHA ARCH" >&2
    exit 2
fi
phase=$1 state=$2 peer=$3 artifacts=$(realpath "$4") revision=$5 arch=$6
case "$state" in enabled|disabled|off|absent) ;; *) exit 2 ;; esac
guest=$(dirname "$(realpath "$0")")
. /etc/os-release
[[ $ID == debian && $VERSION_ID == 13 && $(dpkg --print-architecture) == "$arch" ]]
[[ $revision =~ ^[a-f0-9]{40}$ && $(cat "$artifacts/revision.txt") == "$revision" ]]
out=/var/lib/amanda-revival/inetd-upgrade

case "$phase" in
prepare)
    mkdir -p /var/lib/amanda-revival
    mkdir "$out" "$out/before"
    printf '%s\n' "$state" "$peer" "$revision" "$arch" > "$out/scenario"
    packages=(amanda-common amanda-client amanda-server)
    for pkg in "${packages[@]}"; do
        [[ $(dpkg-query -W -f='${db:Status-Status}' "$pkg" 2>/dev/null || true) != installed ]] || {
            echo "The inetd upgrade drill requires a fresh Debian 13 reader. Found $pkg." >&2
            exit 1
        }
    done
    apt-get -q -o Acquire::Retries=3 update
    apt-get -qy --no-install-recommends install openbsd-inetd python3 "${packages[@]}"
    dpkg-query -W -f='${binary:Package}\t${Version}\t${Architecture}\n' "${packages[@]}" openbsd-inetd > "$out/before/packages.tsv"
    cp /etc/inetd.conf "$out/before/debian-inetd.conf"
    if [[ $state == off ]]; then
        # An administrator can disable a previously active entry between two
        # APT transactions. An earlier snapshot must not undo that decision.
        (cd "$artifacts" && sha256sum -c SHA256SUMS)
        helper=("$artifacts"/amanda-inetd-migration_*.deb)
        [[ ${#helper[@]} == 1 && -f ${helper[0]} ]]
        apt-get -qy --no-remove --no-install-recommends install "${helper[0]}" 2>&1 | tee "$out/before/helper-install.log"
        [[ $(dpkg-query -W -f='${X-Amanda-Source-Revision}' amanda-inetd-migration) == "$revision" ]]
        cmp "$out/before/debian-inetd.conf" /etc/inetd.conf
    fi
    # Start with the actual Debian stanza. Change the service's whitespace and
    # arguments so restoring a compiled-in default cannot pass this comparison.
    python3 - "$state" <<'PY'
from pathlib import Path
import re
import sys

path = Path("/etc/inetd.conf")
lines = path.read_bytes().splitlines(keepends=True)
entries = [i for i, line in enumerate(lines) if re.match(rb"^amanda\s", line)]
if len(entries) != 1:
    sys.exit("Expected one enabled Debian Amanda entry")
index, = entries
fields = lines[index].split()
if b"-auth=bsdtcp" not in fields or b"amdump" not in fields:
    sys.exit("Expected Debian's bsdtcp Amanda service")
# Local policy permits backups only. Preserve the executable and argv[0].
custom = b"amanda\t\t" + b" ".join(fields[1:fields.index(b"-auth=bsdtcp")+1]) + b"  amdump\n"
prefix = {"enabled": b"", "disabled": b"#", "off": b"#<off># ", "absent": None}[sys.argv[1]]
lines[index:index+1] = [
    b"# locally managed services begin\n",
    *([] if prefix is None else [prefix + custom]),
    b"#daytime stream tcp nowait root internal\n",
    b"# locally managed services end\n",
]
path.write_bytes(b"".join(lines))
PY
    "$guest/inetd-peer.sh" authorize "$peer"
    # Apply the administrator's chosen state before the first probe. Only
    # package maintainer scripts may reload the listener during the upgrade.
    service openbsd-inetd restart
    cp /etc/inetd.conf "$out/before/inetd.conf"
    echo "READY: Debian $arch client prepared for $state inetd upgrade"
    ;;
upgrade)
    diff -u "$out/scenario" <(printf '%s\n' "$state" "$peer" "$revision" "$arch")
    mkdir "$out/after"
    "$guest/install-debs.sh" upgrade "$artifacts" "$revision" "$arch"
    cp /etc/inetd.conf "$out/after/inetd.conf"
    diff -u "$out/before/inetd.conf" "$out/after/inetd.conf"
    echo PASS > "$out/result"
    echo "PASS: $arch $state /etc/inetd.conf preserved byte-for-byte"
    ;;
*) exit 2 ;;
esac
