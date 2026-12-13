# Replay a historical backup

These two captures were produced by running the restore suite on Debian arm64. Each contains a GNU tar level 0 and a level 1 from the same synthetic disk-list entry, on two Amanda file-device volumes. Use them to test a reader built from the current checkout against media written by the released packages.

| File | Writer (server, common and client package version) |
| --- | --- |
| debian12-arm64-3.5.1.tar.gz | Debian 12, 1:3.5.1-11+deb12u2 |
| debian13-arm64-3.5.4.tar.gz | Debian 13, 1:3.5.4-2 |

The outer archive holds the run identity, tapelist, catalog logs, virtual tape slots, writer package and executable identities, and a manifest captured before each backup. The actual tape payloads contain the suite's generated 2 MiB binary, hard link, symlink, empty file and directory, and text fixtures. The second generation adds, deletes, renames and changes files. Replay uses the reader's installed Amanda commands and compares both restored trees to the writer's manifests.

Run these commands from `tests/restore` with a freshly provisioned reader that has passed its local sanity test. The first command verifies the files in this checkout. GNU/Linux users can substitute `sha256sum -c SHA256SUMS`.

```sh
(cd fixtures && shasum -a 256 -c SHA256SUMS)
./run-vagrant.sh debian13
vagrant up debian13 --no-provision
vagrant upload fixtures/debian12-arm64-3.5.1.tar.gz /tmp/writer-media.tgz debian13
vagrant ssh debian13 -c 'sudo /usr/local/lib/amanda-revival/replay-media.sh /tmp/writer-media.tgz'
```

To read both generations from the other writer, repeat the upload and replay using the Debian 13 fixture. The reader prints a PASS for each restored level. Each import creates a separate run directory. Re-importing the same capture into the same guest is refused to preserve its evidence. Use a fresh guest to repeat it.

To produce another capture, run `vagrant ssh debian13 -c 'sudo /usr/local/lib/amanda-revival/export-media.sh' > writer-media.tgz` after a successful synthetic run. Use only trusted captures in a disposable reader. The final restore replays archived ownership and permissions as root.
