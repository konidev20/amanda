#!/usr/bin/env bash
# Invoked by run-package-vagrant.sh after its builder has produced the packages.
set -euo pipefail
tmp=${1:?need runner temporary directory}
out=${2:?need runner output directory}
guest=/var/tmp/tests/restore/guest

start_guest() {
    local vm=$1 mapping=$2
    vagrant up "$vm" --provider=virtualbox --no-provision
    vagrant upload "$tmp/harness.tar" /tmp/amanda-harness.tar "$vm"
    vagrant ssh "$vm" -c "
        set -eu
        tar -xf /tmp/amanda-harness.tar -C /var/tmp
        echo '$mapping' | sudo tee -a /etc/hosts >/dev/null"
}

start_guest package-peer '192.168.58.10 amanda-reader'
vagrant ssh package-peer -c "sudo $guest/inetd-peer.sh install $AMANDA_ARCH" 2>&1 | tee "$out/peer-install.log"

for state in enabled disabled off absent; do
    logdir="$out/$state"
    mkdir "$logdir"
    start_guest package-reader '192.168.58.11 amanda-peer'
    vagrant upload "$tmp/debs.tar" /tmp/amanda-debs.tar package-reader
    vagrant ssh package-reader -c 'mkdir /var/tmp/amanda-debs && tar -xf /tmp/amanda-debs.tar -C /var/tmp/amanda-debs'
    expected=$state
    [[ $state != off ]] || expected=disabled
    for phase in prepare upgrade; do
        vagrant ssh package-reader -c "sudo $guest/inetd-upgrade-state.sh $phase $state amanda-peer /var/tmp/amanda-debs $AMANDA_SOURCE_SHA $AMANDA_ARCH" \
            2>&1 | tee "$logdir/reader-$phase.log"
        vagrant ssh package-peer -c "sudo $guest/inetd-peer.sh probe $expected amanda-reader" \
            2>&1 | tee "$logdir/peer-$phase.log"
    done
    vagrant ssh package-reader -c 'sudo tar -C /var/lib/amanda-revival -czf - inetd-upgrade package-verification' > "$logdir/evidence.tar.gz"
    vagrant destroy -f package-reader
done
