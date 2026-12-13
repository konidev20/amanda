# Check the Amanda protocol between two guests

Use two disposable guests with different Amanda installations. In each direction this drill contacts the remote peer through Amanda's SSH security driver, compares its NOOP feature bitmap with the recipient's local advertisement and sends a remote amgtar selfcheck for a temporary disk list entry. The request uses the intersection of both peers' feature sets. A passing selfcheck must identify that entry and contain only successful or informational messages. Full peer backup and index streams require a separate test.

With the Debian 13 and Ubuntu 24.04 guests from the [restore suite](../README.md), run from `tests/restore`:

```sh
./run-vagrant.sh debian13 ubuntu2404
vagrant up debian13 ubuntu2404 --no-provision
state=$(mktemp -d)
vagrant ssh-config debian13 --host default > "$state/a.ssh"
vagrant ssh-config ubuntu2404 --host default > "$state/b.ssh"
./interop/peers.sh "$state/a.ssh" "$state/b.ssh" "$state/results"
cat "$state/results/a-to-b.result" "$state/results/b-to-a.result"
```

You can also use the source-build guest for either peer. Supply its Vagrant SSH configuration using the same `--host default` alias. The results directory must be new. It records each amservice executable's version and SHA-256, the two local advertisements, the common bits, and both remote replies.

The host connects to Vagrant's existing loopback SSH ports. A temporary loopback listener in each sending guest forwards the control session to the receiving guest. Each peer key is restricted to amandad's NOOP and selfcheck services under the backup account. The drill uses OpenSSH's secondary authorized-key and host-key databases. They must be enabled and absent at startup. The normal Vagrant login keys and backup user's known hosts remain available throughout. Only run one drill per guest pair at a time. Each service request is time-limited, and on exit the drill removes its temporary entries, keys, work directories and forwards. Stop the guests with `vagrant halt debian13 ubuntu2404`.
