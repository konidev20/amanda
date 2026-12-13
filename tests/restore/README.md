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

The runner builds the committed checkout in a Debian 13 VM and transfers the resulting `amanda-common`, `amanda-client` and `amanda-server` packages to a separate Debian 13 runtime VM. APT resolves their dependencies from Debian. The runtime checks the package architecture and embedded Git revision and compares the installed Amanda executables with the package contents before running the full and level-1 restore drill described above.

The runner prints the path to a new directory under `tests/restore/results/`. It keeps the three `.deb` files, checksums and revision in `debs/`, the two console logs and the recovery evidence. The two VMs run sequentially and the runner removes them on exit. To check the saved packages and find the two restored manifests, run these commands from the printed results directory. On macOS, use `shasum -a 256 -c SHA256SUMS` for the checksum step.

```sh
(cd debs && sha256sum -c SHA256SUMS)
tar -tzf evidence.tar.gz | grep -E 'level[01][.](expected|actual)[.]json$'
```

Run the command on an amd64 host for native amd64 coverage or on an arm64 host for native arm64 coverage. GitHub Actions runs both architectures for pull requests and pushes to `main`. The PR jobs exercise GitHub’s test merge commit. The push jobs exercise the commit on `main`. Each job uploads `packaged-restore-debian13-amd64` or `packaged-restore-debian13-arm64`, with the packages and checksums under `packages/` plus the build log, restore log and evidence archive.

## Compare a distribution or package build

```sh
./tests/restore/run-vagrant.sh debian13 debian12 ubuntu2404
```

The named guests exercise the distribution packages for Debian 13, Debian 12 and Ubuntu 24.04. Each runs separately. Run on an amd64 host and an arm64 host for both native architectures. To select explicitly, set `AMANDA_ARCH=amd64` or `arm64` with a matching provider and box. Use a distinct Vagrant state directory when switching architectures or artifact sets.

To exercise local Debian packages, set `AMANDA_DEB_DIR` to a directory containing matching `amanda-common`, `amanda-client` and `amanda-server` binary packages for the chosen guest. For example:

```sh
AMANDA_DEB_DIR=/absolute/path/to/debs ./tests/restore/run-vagrant.sh debian13
```

For a recovery on a second system, use the [historical Debian virtual tapes](fixtures/README.md). The [two-peer SSH drill](interop/README.md) checks feature advertisement and client selfcheck across independently installed peers.

The default Bento boxes use version `202510.26.0`. Set `AMANDA_BOX`, `AMANDA_BOX_VERSION` and `AMANDA_BOX_URL` to use your own verified image and Vagrant catalog metadata. Apply an OS-specific override to one target at a time. HashiCorp lists 31 December 2026 as the end of HCP Vagrant registry operations. [Vagrant box metadata](https://developer.hashicorp.com/vagrant/docs/boxes/format) · [Registry notice](https://developer.hashicorp.com/hcp/docs/vagrant/hcp-vagrant-eol)
