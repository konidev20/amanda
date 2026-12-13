# Test a full and incremental restore

The default run builds the current Git commit in a disposable Debian 13 VM. Amanda backs up a synthetic directory using the local client and a two-slot disk changer. It writes a full backup, changes the source, then writes a level-1 incremental. It fetches each image through Amanda and uses GNU tar to restore it into a separate directory.

## Run the source check locally

Install Git, Vagrant 2.4 or newer and a VirtualBox provider compatible with your host. Allow two virtual CPUs, 2 GiB of guest memory, disk space for the box and build, and network access to the box and Debian package mirrors. From a full checkout with tags, run:

```sh
./tests/restore/run-vagrant.sh
```

Commit any source changes you want to test first. The runner transfers a Git bundle to the VM and checks the commit ID before building. Amanda is installed inside the guest. A successful run prints PASS and saves its evidence under `tests/restore/results/`. The command exits nonzero if the build, backup, restore, comparison or evidence collection fails.

Each source run records the compiler/build output and the source revision. The recovery evidence includes a package or binary identity, the catalog after each backup, and expected and actual JSON manifests. To inspect the installed guest after the runner has halted it:

```sh
cd tests/restore
vagrant up source --no-provision
vagrant ssh source -c 'sudo cat /var/lib/amanda-revival/latest/evidence/checks.tsv'
vagrant ssh source -c 'sudo cat /var/lib/amanda-revival/latest/evidence/catalog-after-1.txt'
vagrant halt source
```

The catalog should show a level 0 on LAB-01 and a level 1 on LAB-02. To remove the test VM and its guest-only files, use `vagrant destroy source` after saving any evidence you need.

## What a pass establishes

- The changer sees both labels, the DLE passes `amcheck`, and `amcheckdump` reads and validates the written images.
- The level-0 restore matches a manifest generated before the full backup. It checks names, file types, SHA-256 content hashes, sizes, permission bits, numeric UID/GID, symlink targets and hard-link relationships.
- The level-1 image applies on top of that verified full restore. An appended file, a new file, a renamed file and a deletion must all match the second manifest. Spaced and UTF-8 names and an empty directory are included.
- GNU tar must reject a copy truncated inside a data member. The manifest comparison must detect bytes deliberately appended to a restored file.

GitHub Actions runs the same source build and restore checks on pull requests to `main` and pushes to `main`. The hosts use native amd64 and arm64 runners with a disposable Debian 13 environment. Each job tests the revision checked out for its event, then verifies the fixture checksums and restores both levels from virtual tapes written by Debian’s Amanda 3.5.1 and 3.5.4 packages. Download the per-architecture evidence from the workflow run to investigate a failure. For these checks, virtual tapes and synthetic files supply all test data.

## Build and restore from Debian packages

From a full checkout with tags, run the following command with Git, Vagrant 2.4+ and VirtualBox installed:

```sh
./tests/restore/run-package-vagrant.sh
```

The runner builds the committed checkout in a Debian 13 VM and transfers the resulting `amanda-common`, `amanda-client`, `amanda-server` and `amanda-inetd-migration` packages to a separate Debian 13 runtime VM. APT resolves their dependencies from Debian. The runtime checks the package architecture and embedded Git revision and compares the installed Amanda executables with the package contents before running the full and level-1 restore drill described above.

The runner prints the path to a new directory under `tests/restore/results/`. It keeps the four `.deb` files, checksums and revision in `debs/`, the two console logs and the recovery evidence. The two VMs run sequentially and the runner removes them on exit. To check the saved packages and find the two restored manifests, run these commands from the printed results directory. On macOS, use `shasum -a 256 -c SHA256SUMS` for the checksum step.

```sh
(cd debs && sha256sum -c SHA256SUMS)
tar -tzf evidence.tar.gz | grep -E 'level[01][.](expected|actual)[.]json$'
```

Run the command on an amd64 host for native amd64 coverage or on an arm64 host for native arm64 coverage. GitHub Actions runs both architectures for pull requests and pushes to `main`. The PR jobs exercise GitHub’s test merge commit. The push jobs exercise the commit on `main`. Each job uploads `packaged-restore-debian13-amd64` or `packaged-restore-debian13-arm64`, with the packages and checksums under `packages/` plus the build log, restore log and evidence archive.

## Test an in-place upgrade from Debian 13

From a full checkout with tags, run the following command on an amd64 or arm64 host with Git, Vagrant 2.4+ and VirtualBox. The builder and reader each use two virtual CPUs and 2 GiB of memory and run sequentially. The guests need network access to Debian’s package mirrors.

```sh
./tests/restore/run-package-vagrant.sh --upgrade
```

The builder produces the fork packages from committed HEAD. The reader starts with Debian 13’s `amanda-common`, `amanda-client` and `amanda-server`. It creates a site configuration and writes two virtual tapes, first a full backup and then a level-1 incremental containing additions, a rename, a change and a deletion. APT installs the migration helper and upgrades the three installed packages in one transaction. The test chooses dpkg’s keep-local-configuration policy (`--force-confold`).

The upgraded reader must find the original disk and both backup levels in the existing catalog. It fetches the full image from the first volume, restores it into an empty directory, then applies the incremental from the second volume. The restored trees must match the corresponding manifests recorded before each backup. The test compares the site’s `amanda.conf` and `disklist`, locally edited `/etc/amandahosts`, `/etc/amanda-security.conf` and `/etc/xinetd.d/amanda`, and their permissions and ownership. It also compares the tapelist, indexes, curinfo, dump logs, `amandates`, GNU tar lists and original virtual volumes. The live source, previous extraction and staging copies are removed before the upgraded reader runs.

The runner prints a directory under `tests/restore/results/package-upgrade-*/` containing `debs/`, `build.log`, `restore.log` and `evidence.tar.gz`. From that directory you can inspect the exact package transitions and the result:

```sh
tar -xzOf evidence.tar.gz package-verification/transaction.log | grep ' upgrade amanda-'
tar -xzOf evidence.tar.gz upgrade/checks.tsv
tar -xzOf evidence.tar.gz upgrade/after/catalog.rows
tar -xzOf evidence.tar.gz upgrade/result
```

The drill also compares the original and upgraded Amanda entries in `upgrade/{before,after}/inetd-amanda.txt`. The following remote-access drill exercises the listener itself.

GitHub Actions runs the same upgrade on native Debian 13 amd64 and arm64 environments. Download `package-upgrade-debian13-amd64` or `package-upgrade-debian13-arm64` for the log and evidence. Paths inside the CI evidence archive start with `var/lib/amanda-revival/`. The matching `packaged-restore-debian13-*` artifact contains the tested binaries and their checksums.

## Test remote inetd access across a Debian 13 upgrade

From a full checkout with tags, run the following command on an amd64 or arm64 host with Git, Vagrant 2.4+ and VirtualBox. Allow 4 GiB of guest memory for the two Debian 13 VMs that run together, plus disk space for the builder and access to the Debian mirrors.

```sh
./tests/restore/run-package-vagrant.sh --inetd-upgrade
```

The runner builds the packages once, halts the builder and starts a stock Debian Amanda peer. For each row below, it provisions a fresh Debian client and connects the two VMs through a private VirtualBox switch. It exercises the real client before and after upgrading, using the same peer, client address and authorization. It compares the entire `/etc/inetd.conf` byte for byte, including unrelated entries and the custom service arguments.

| Initial Amanda entry | Expected from the peer before and after upgrade |
| --- | --- |
| Enabled, with custom spacing and an `amdump`-only service list | Amanda advertises its features and the remote `amgtar` selfcheck succeeds for the test directory over `bsdtcp` on TCP port 10080 |
| Commented by the administrator with `#` | The client answers ping and refuses the TCP connection |
| Disabled by `update-inetd` with `#<off>#` | The client answers ping and refuses the TCP connection |
| Deleted by the administrator | The client answers ping and refuses the TCP connection |

The `#<off>#` case installs the migration helper while the service is still enabled, then disables it before upgrading the remaining packages. This checks that the latest administrator choice wins.

The runner prints the path to `tests/restore/results/inetd-upgrade-*/` and removes its VMs on exit. In the results directory, inspect `enabled/peer-upgrade.log` for the Amanda reply or `off/peer-upgrade.log` for the refusal. Each state has an `evidence.tar.gz` with the before/after configuration and the dpkg transaction. GitHub Actions runs the same cases on native amd64 and arm64. Download `package-inetd-debian13-amd64` or `package-inetd-debian13-arm64` from the workflow run.

For an upgrade using local files, include the matching `amanda-inetd-migration` package alongside the runtime packages. From a directory containing the four built packages, use `sudo apt install ./*.deb`. Debian 13’s outgoing `amanda-common` removes its inetd entry during unpack. The new common package pre-depends on the helper so dpkg can preserve the site’s existing entry before that removal. [Debian maintainer script](https://sources.debian.org/src/amanda/1%3A3.5.4-2/debian/amanda-common.prerm/)

If another process changes overlapping lines during unpack, the helper leaves the live file in place and prints the path to a private `/var/lib/amanda-inetd-migration/inetd.conf.conflict.*` copy. Compare that copy with `/etc/inetd.conf`, reconcile the intended service settings, then reload the running inetd.

## Compare a distribution or package build

```sh
./tests/restore/run-vagrant.sh debian13 debian12 ubuntu2404
```

The named guests exercise the distribution packages for Debian 13, Debian 12 and Ubuntu 24.04. Each runs separately. Run on an amd64 host and an arm64 host for both native architectures. To select explicitly, set `AMANDA_ARCH=amd64` or `arm64` with a matching provider and box. Use a distinct Vagrant state directory when switching architectures or artifact sets.

To exercise local Debian packages, set `AMANDA_DEB_DIR` to a directory containing matching `amanda-common`, `amanda-client` and `amanda-server` binary packages for the chosen guest. Include the matching `amanda-inetd-migration` when testing fork builds that depend on it. For example:

```sh
AMANDA_DEB_DIR=/absolute/path/to/debs ./tests/restore/run-vagrant.sh debian13
```

For a recovery on a second system, use the [historical Debian virtual tapes](fixtures/README.md). The [two-peer SSH drill](interop/README.md) checks feature advertisement and client selfcheck across independently installed peers.

The default Bento boxes use version `202510.26.0`. Set `AMANDA_BOX`, `AMANDA_BOX_VERSION` and `AMANDA_BOX_URL` to use your own verified image and Vagrant catalog metadata. Apply an OS-specific override to one target at a time. HashiCorp lists 31 December 2026 as the end of HCP Vagrant registry operations. [Vagrant box metadata](https://developer.hashicorp.com/vagrant/docs/boxes/format) · [Registry notice](https://developer.hashicorp.com/hcp/docs/vagrant/hcp-vagrant-eol)
