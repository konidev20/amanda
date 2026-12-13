#!/usr/bin/env bash
# Run on the two disposable Debian 13 machines used for an inetd upgrade test.
set -euo pipefail
export LC_ALL=C DEBIAN_FRONTEND=noninteractive PATH=/usr/sbin:/usr/bin:/sbin:/bin

usage() {
    echo "Usage: sudo $0 {install ARCH | authorize PEER_HOST | probe {enabled|disabled|absent} READER_HOST}" >&2
    exit 2
}

(( EUID == 0 && $# >= 2 )) || usage
. /etc/os-release
[[ $ID == debian && $VERSION_ID == 13 ]]

# Both the authorization and the probe must identify a different machine.
remote_ipv4() {
    python3 - "$1" <<'PY'
import ipaddress
import socket
import sys

address = ipaddress.IPv4Address(socket.gethostbyname(sys.argv[1]))
with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as sock:
    sock.connect((str(address), 10080))
    source = sock.getsockname()[0]
if address.is_loopback or address.is_unspecified or address.is_multicast or source == str(address):
    sys.exit(f"Expected a remote IPv4 peer, got {address} from {source}")
print(address)
PY
}

dle=/var/lib/amanda-revival/inetd-upgrade/dle
case $1 in
    install)
        [[ $# == 2 && $(dpkg --print-architecture) == "$2" ]] || usage
        apt-get -q -o Acquire::Retries=3 update
        # amanda-common supplies amservice and ambind. The packaged ambind
        # also requires the security policy provided by amanda-client.
        apt-get -qy --no-install-recommends install amanda-common amanda-client iputils-ping python3
        dpkg-query -W -f='Peer package: ${Package} ${Version} ${Architecture}\n' amanda-common amanda-client
        ;;

    authorize)
        [[ $# == 2 ]] || usage
        address=$(remote_ipv4 "$2")
        [[ -f /etc/amandahosts && $(realpath /var/backups/.amandahosts) == /etc/amandahosts ]]
        # Debian 3.5.4 matches the reverse-resolved name in its hosts ACL.
        name=$(getent hosts "$address" | awk 'NR == 1 {print $2}')
        [[ $name =~ ^[[:alnum:]][[:alnum:].-]*$ ]] || { echo "No peer name for $address" >&2; exit 1; }
        printf '\n%s backup noop selfcheck\n' "$name" >> /etc/amandahosts
        install -d -m 0750 -o backup -g backup "$dle"
        ;;

    probe)
        [[ $# == 3 ]] || usage
        address=$(remote_ipv4 "$3")
        # Prove the same target is alive even when its Amanda listener is disabled.
        # A newly booted guest can lose the first probe during neighbor discovery.
        for attempt in 1 2 3; do
            if ping -4 -n -c 1 -W 3 "$address"; then break; fi
            if [[ $attempt == 3 ]]; then
                echo "The remote host $address did not answer ping" >&2
                exit 1
            fi
        done
        case $2 in
            enabled)
                request=(timeout -k 5 45 runuser -u backup -- amservice)
                noop=$("${request[@]}" -f /dev/null "$address" bsdtcp noop) || {
                    printf 'Remote NOOP failed: %s\n' "$noop" >&2
                    exit 1
                }
                selfcheck=$(printf '<dle><program>APPLICATION</program><backup-program><plugin>amgtar</plugin></backup-program><disk>%s</disk></dle>\n' "$dle" |
                    "${request[@]}" "$address" bsdtcp selfcheck) || {
                    printf 'Remote selfcheck failed: %s\n' "$selfcheck" >&2
                    exit 1
                }
                printf '%s\n%s\n' "$noop" "$selfcheck" |
                    python3 "$(dirname "$0")/verify-remote.py" "$dle"
                ;;
            disabled|absent)
                # Timeouts, DNS failures and responses from unexpected listeners all fail.
                python3 - "$address" <<'PY'
import socket
import sys

target = (sys.argv[1], socket.getservbyname("amanda", "tcp"))
with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as sock:
    sock.settimeout(5)
    try:
        sock.connect(target)
    except ConnectionRefusedError:
        print(f"PASS remote {target[0]}:{target[1]} refused Amanda TCP connection")
    else:
        sys.exit(f"Unexpected listener on {target[0]}:{target[1]}")
PY
                ;;
            *) usage ;;
        esac
        ;;
    *) usage ;;
esac
