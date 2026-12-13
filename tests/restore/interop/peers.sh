#!/usr/bin/env bash
# Run from a POSIX host against two disposable lab VMs, using Vagrant's SSH configs.
set -euo pipefail
if [[ $# != 3 ]]; then echo "Usage: peers.sh SENDER_A_SSH_CONFIG SENDER_B_SSH_CONFIG NEW_RESULTS_DIRECTORY" >&2; exit 2; fi
a=$1
b=$2
out=$3
ports=()
for cfg in "$a" "$b"; do
    address=$(ssh -G -F "$cfg" default 2>/dev/null | awk '$1=="hostname"{print $2}')
    guest_port=$(ssh -G -F "$cfg" default 2>/dev/null | awk '$1=="port"{print $2}')
    [[ $address = 127.0.0.1 && $guest_port =~ ^[0-9]+$ ]] || { echo "Expected a Vagrant loopback SSH port" >&2; exit 2; }
    ports+=("$guest_port")
done
[[ ${ports[0]} != "${ports[1]}" ]] || { echo "Supply two distinct guests" >&2; exit 2; }
mkdir "$out"
tmp=$(mktemp -d /tmp/amanda-peer.XXXXXXXX)
tag=PeerDrill-${tmp##*.}
port=22840
options=(-o BatchMode=yes -o ConnectTimeout=8 -o ServerAliveInterval=10 -o ServerAliveCountMax=2)
run() { local cfg=$1; shift; ssh "${options[@]}" -F "$cfg" default "$@"; }
lab_path="/tmp/$tag"
jobs=()
cleanup() {
    for job in "${jobs[@]:-}"; do [[ -z "$job" ]] || kill "$job" 2>/dev/null || true; done
    for cfg in "$a" "$b"; do
        run "$cfg" bash -s -- "$tag" <<'CLEAN' || true
set -eu
tag=$1
for keyfile in "$HOME/.ssh/authorized_keys2" /etc/ssh/ssh_known_hosts2; do
    if [[ ! -L $keyfile && -f $keyfile ]] && [[ $(wc -l < "$keyfile") = 1 ]] && grep -q " $tag$" "$keyfile"; then
        sudo rm -f -- "$keyfile"
    fi
done
[[ $tag =~ ^PeerDrill-[a-zA-Z0-9]{8}$ ]] && sudo rm -rf -- "/tmp/$tag"
CLEAN
    done
    rmdir "$tmp" 2>/dev/null || true
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
prepare() {
    local cfg=$1 label=$2
    run "$cfg" bash -s -- "$tag" <<'PREPARE' > "$out/$label.environment"
set -eu
d=/tmp/$1
sudo mkdir -m 0750 "$d"
sudo chown backup:backup "$d"
sudo -u backup ssh-keygen -q -N '' -t ed25519 -f "$d/id" -C "$1"
sudo -u backup mkdir -p "$d/dle"
printf '%s\n' "$1" | sudo -u backup tee "$d/dle/record" >/dev/null
# These optional OpenSSH key databases must be unused. Keep the Vagrant
# login key and the backup user's existing host keys separate from the drill.
sudo /usr/sbin/sshd -T | grep '^authorizedkeysfile ' | grep -qw '.ssh/authorized_keys2'
sudo -u backup ssh -G 127.0.0.1 2>/dev/null | grep '^globalknownhostsfile ' | grep -qw '/etc/ssh/ssh_known_hosts2'
for keyfile in "$HOME/.ssh/authorized_keys2" /etc/ssh/ssh_known_hosts2; do
    [[ ! -e $keyfile && ! -L $keyfile ]] || { echo "Already present: $keyfile" >&2; exit 1; }
done
hostname
uname -sm
sudo -u backup /usr/sbin/amservice --version
sha256sum /usr/sbin/amservice
if test -x /usr/libexec/amanda/amandad; then echo /usr/libexec/amanda/amandad; else test -x /usr/lib/amanda/amandad && echo /usr/lib/amanda/amandad; fi
PREPARE
}
prepare "$a" a
prepare "$b" b
direction() {
    local sender=$1 recipient=$2 label=$3 daemon=$4 peer_port=$5
    local pubkey hostkey features
    pubkey=$(run "$sender" "sudo cat $lab_path/id.pub")
    hostkey=$(run "$recipient" 'cat /etc/ssh/ssh_host_ed25519_key.pub' | cut -d' ' -f1-2)
    printf 'restrict,command="sudo -n --preserve-env=SSH_CONNECTION -u backup %s -auth=ssh noop selfcheck" %s\n' "$daemon" "$pubkey" |
        run "$recipient" 'set -C; umask 077; cat > "$HOME/.ssh/authorized_keys2"'
    printf '[127.0.0.1]:%s %s %s\n' "$port" "$hostkey" "$tag" |
        run "$sender" 'sudo sh -c "set -C; umask 022; cat > /etc/ssh/ssh_known_hosts2"'
    # The listener exists on the sender VM's loopback interface for this direction only.
    ssh "${options[@]}" -NT -o ExitOnForwardFailure=yes -R "127.0.0.1:$port:127.0.0.1:$peer_port" -F "$sender" default &
    jobs+=("$!")
    for ((i=0;i<30;i++)); do
        if run "$sender" "ss -H -lnt 'sport = :$port' | grep -q 127.0.0.1"; then break; fi
        sleep 0.2
    done
    kill -0 "${jobs[${#jobs[@]}-1]}"
    run "$recipient" "timeout 45 sudo -u backup /usr/sbin/amservice -f /dev/null localhost local noop" > "$out/$label.expected-noop"
    run "$sender" "timeout 45 sudo -u backup /usr/sbin/amservice -f /dev/null localhost local noop" > "$out/$label.sender-noop"
    features=$(python3 - "$out/$label.sender-noop" "$out/$label.expected-noop" <<'FEATURES'
from pathlib import Path
import re
import sys
def bits(p):
    return bytes.fromhex(re.search(r"^OPTIONS features=([0-9a-f]+);", Path(p).read_text())[1])
print(bytes(x & y for x, y in zip(bits(sys.argv[1]), bits(sys.argv[2]))).hex())
FEATURES
)
    printf '%s\n' "$features" > "$out/$label.common-features"
    run "$sender" bash -s -- "$tag" "$port" "$daemon" "$features" <<'PROBE'  > "$out/$label.reply" 2> "$out/$label.stderr"
set -eu
d=/tmp/$1
client=(timeout 45 sudo -u backup /usr/sbin/amservice "-oclient-port=$2" "-ossh-keys=$d/id" "-oclient-username=vagrant" "-oamandad-path=$3")
"${client[@]}" -f /dev/null 127.0.0.1 ssh noop
printf '<dle>\n<program>APPLICATION</program>\n<backup-program><plugin>amgtar</plugin></backup-program>\n<disk>%s/dle</disk>\n</dle>\n' "$d" |
    "${client[@]}" --features "$4" 127.0.0.1 ssh selfcheck
PROBE
    python3 "$(dirname "$0")/../guest/verify-remote.py" "$lab_path/dle" "$out/$label.expected-noop" \
        < "$out/$label.reply" | tee "$out/$label.result"
}
direction "$a" "$b" a-to-b "$(tail -1 "$out/b.environment")" "${ports[1]}"
direction "$b" "$a" b-to-a "$(tail -1 "$out/a.environment")" "${ports[0]}"
