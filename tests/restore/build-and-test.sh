#!/usr/bin/env bash
# Build the supplied checkout and exercise its installed commands in a disposable guest.
set -euo pipefail
if [[ $# != 1 || $EUID == 0 ]]; then
    echo "Usage: $0 CHECKOUT (run as its owner with sudo in a disposable Debian 13 guest)" >&2
    exit 2
fi
. /etc/os-release
[[ $ID == debian && $VERSION_ID == 13 ]] || { echo "This build recipe requires Debian 13" >&2; exit 2; }
cd "$1"
src=$(pwd -P)
[[ -x ./autogen && -f tests/restore/guest/sanity.sh ]] || { echo "Expected an Amanda checkout" >&2; exit 2; }
for package in amanda-server amanda-common amanda-client; do
    if [[ $(dpkg-query -W -f='${db:Status-Status}' "$package" 2>/dev/null || true) == installed ]]; then
        echo "Use a fresh source-test guest. Found installed package $package." >&2
        exit 2
    fi
done

logs=/var/lib/amanda-revival/build-logs
sudo install -d -m 0755 "$logs"
logs=$(sudo mktemp -d "$logs/run-XXXXXXXX")
sudo chown "$(id -u):$(id -g)" "$logs"
echo "Build logs: $logs"
stage() {
    local label=$1
    shift
    echo "Running $label"
    "$@" > "$logs/$label.log" 2>&1 || { tail -80 "$logs/$label.log" >&2; return 1; }
}

stage apt-update sudo apt-get -q update
stage dependencies sudo env DEBIAN_FRONTEND=noninteractive apt-get -qy install --no-install-recommends \
    git ca-certificates build-essential autoconf automake libtool libtool-bin gettext autopoint \
    pkgconf bison flex gawk swig perl libperl-dev libglib2.0-dev libssl-dev \
    libcurl4-openssl-dev libreadline-dev libncurses-dev libtirpc-dev \
    xsltproc docbook-xml docbook-xsl gnuplot-nox bsd-mailx dump \
    libjson-perl libxml-simple-perl libipc-run-perl libencode-locale-perl libio-socket-ssl-perl \
    lsb-release procps netbase openssh-client python3 tar diffutils

revision=$(git rev-parse --verify HEAD)
echo "$revision" | tee "$logs/revision.txt"
dpkg-query -W > "$logs/packages.txt"
stage autogen ./autogen
stage configure ./configure --prefix=/usr --sysconfdir=/etc --with-user=backup --with-group=backup --enable-manpage-build
stage architecture tests/restore/check-package-architecture.sh "$src"
stage scribe perl tests/restore/scribe-no-space.t "$src"
stage build make -j2
stage check make -j2 check
stage install sudo make install
sudo ldconfig

# The native tests can create logs owned by the build user. Leave them in
# the build evidence and give the installed services their own debug state.
if [[ -e /tmp/amanda ]]; then
    sudo mv /tmp/amanda "$logs/pre-install-debug"
fi
sudo install -d -m 0700 -o backup -g backup /tmp/amanda /usr/var/amanda/gnutar-lists
sudo install -m 0644 -o root -g root /etc/amanda/amanda-security.conf /etc/amanda-security.conf
printf 'amgtar:gnutar_path=%s\n' "$(realpath /usr/bin/tar)" | sudo tee -a /etc/amanda-security.conf >/dev/null

sudo env AMANDA_SOURCE_SHA="$revision" tests/restore/guest/sanity.sh source
