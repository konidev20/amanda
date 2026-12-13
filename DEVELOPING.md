# Notes for Developers

This document covers the basics of working with the Amanda codebase.

## Build System

Amanda uses Autotools (autoconf, automake, libtool) with Gnulib for portability.

```bash
./autogen          # Generate configure script
./configure        # Configure for your system
make               # Build
make check         # Run native unit tests
```

## Directory Structure

| Directory | Contents |
|-----------|----------|
| `common-src/` | Shared C library (security, protocol, utilities) |
| `client-src/` | Client-side code (sendbackup, sendsize, rundump, runtar) |
| `server-src/` | Server-side code (driver, dumper, planner, amvault) |
| `device-src/` | Device API (tape, file, S3, NDMP, diskflat) |
| `amandad-src/` | Amanda daemon |
| `xfer-src/` | Transfer API |
| `ndmp-src/` | NDMP protocol support |
| `application-src/` | Application plugins (amgtar, amstar, amsamba, ampgsql) |
| `perl/Amanda/` | Perl modules |
| `rest-server/` | REST API server (Perl/Dancer2) |
| `installcheck/` | Test suite (Perl-based) |
| `config/` | M4 macros, Gnulib, automake fragments |
| `example/` | Sample configurations |
| `packaging/` | Build scripts for deb, rpm, tar |

## Updating Gnulib

Gnulib should be updated periodically for compatibility with newer systems.

1. Clone gnulib:
   ```bash
   git clone https://git.savannah.gnu.org/git/gnulib.git /tmp/gnulib
   ```

2. Run the regenerate script from the Amanda root:
   ```bash
   GNULIB_TOOL=/tmp/gnulib/gnulib-tool ./gnulib/regenerate/regenerate
   ```

3. Review changes, test the build, and commit.

4. Update the gnulib commit reference in `gnulib/regenerate/regenerate`.

## Updating Libtool

```bash
libtoolize --force --copy
```

Review changes with `git status`, test, and commit.

## Updating Gettext

```bash
po/reautopoint
```

Review changes, test, and commit.

## Testing

To build the current Git commit and verify a full and an incremental restore in a disposable Debian 13 VM, run this from the repository root:

```bash
./tests/restore/run-vagrant.sh
```

The guest runs the native unit tests and compares the restored trees with manifests recorded before each backup. See the [restore suite guide](tests/restore/README.md) for prerequisites, package baselines and saved results.

To build the Debian packages for the same commit, install them in a clean VM and run that restore drill with the packaged binaries, run `./tests/restore/run-package-vagrant.sh`. The [package testing guide](tests/restore/README.md#build-and-restore-from-debian-packages) covers local runs and CI artifacts.

To test an in-place upgrade from Debian 13’s packages with pre-existing backups and catalog data, run `./tests/restore/run-package-vagrant.sh --upgrade`. See the [upgrade drill](tests/restore/README.md#test-an-in-place-upgrade-from-debian-13).

To verify remote client access before and after that upgrade, run `./tests/restore/run-package-vagrant.sh --inetd-upgrade`. The [inetd drill](tests/restore/README.md#test-remote-inetd-access-across-a-debian-13-upgrade) covers enabled, disabled and absent listeners.

The separate `make installcheck` suite exercises an installed Amanda build. Run it in a disposable test environment. Its harness can overwrite `amanda-client.conf` and `amandates`.

## Coding Conventions

- **C**: K&R style, 4-space indentation, follow existing patterns
- **Perl**: `use strict; use warnings;`, follow `perl/Amanda/` patterns
- **Shell**: POSIX sh unless bash is required

## Commit Messages

Use a prefix and short summary:

```
fix: correct S3 multipart upload retry logic
feat: add --delayed option to amvault
docs: update installation guide
```
