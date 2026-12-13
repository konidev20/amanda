#!/bin/sh
# Check legacy DEB template substitution using real dpkg architecture data.
set -eu
cd "${1:?Usage: check-package-architecture.sh PATH_TO_AMANDA_SOURCE}"
tempdir=$(mktemp -d)
trap 'rm -rf "$tempdir"' EXIT
printf '%s\n' '%%PKG_ARCH%%|%%MULTIARCH%%|%%PKG_SUFFIX%%' > "$tempdir/template"
for arch in arm64 amd64 armhf i386 ppc64el riscv64 s390x; do
    tuple=$(dpkg-architecture -a"$arch" -qDEB_HOST_MULTIARCH)
    dpkg-architecture -a"$arch" -c perl packaging/common/substitute.pl "$tempdir/template" "$tempdir/out"
    actual=$(cat "$tempdir/out")
    case "$actual" in
        "$arch|$tuple|Debian"*"_$arch.deb"|"$arch|$tuple|Ubuntu"*"_$arch.deb") ;;
        *) echo "Unexpected Debian architecture fields: $actual" >&2; exit 1 ;;
    esac
    dpkg-architecture -a"$arch" -c perl packaging/common/substitute.pl \
        packaging/deb/client/amanda-backup-client.dirs.src "$tempdir/dirs"
    grep -Fxq "usr/lib/$tuple/amanda/application" "$tempdir/dirs"
    printf '%s\n' "$actual"
done
