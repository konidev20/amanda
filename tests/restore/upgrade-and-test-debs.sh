#!/usr/bin/env bash
# A Debian writer and the upgraded fork reader share one disposable machine.
set -euo pipefail
export LC_ALL=C DEBIAN_FRONTEND=noninteractive PATH=/usr/sbin:/usr/bin:/sbin:/bin
if [[ $# != 3 || $EUID != 0 ]]; then
    echo "Usage in a fresh Debian 13 runtime: sudo $0 DEB_DIRECTORY GIT_SHA ARCH" >&2
    exit 2
fi
artifacts=$(realpath "$1")
revision=$2
arch=$3
guest=$(dirname "$(realpath "$0")")/guest
. /etc/os-release
[[ $ID == debian && $VERSION_ID == 13 && $(dpkg --print-architecture) == "$arch" ]]
[[ $revision =~ ^[a-f0-9]{40}$ && $(cat "$artifacts/revision.txt") == "$revision" ]]
lab=/var/lib/amanda-revival
out=$lab/upgrade
mkdir -p "$lab"
mkdir "$out" "$out/before" "$out/after"
pass() { printf 'PASS\t%s\n' "$*" | tee -a "$out/checks.tsv"; }
am() { timeout -k 10 240 runuser -u backup -- "$@" </dev/null; }

packages=(amanda-common amanda-client amanda-server)
for package in "${packages[@]}"; do
    if [[ $(dpkg-query -W -f='${db:Status-Status}' "$package" 2>/dev/null || true) == installed ]]; then
        echo "The upgrade drill needs a fresh runtime. Found $package." >&2
        exit 1
    fi
done
apt-get -q -o Acquire::Retries=3 update
# Debian 3.5.4's amlabel uses Encode::Locale. python3-apt records the signed
# distribution origins of the installed baseline without assuming a point release.
apt-get -qy --no-install-recommends install python3-apt libencode-locale-perl "${packages[@]}"
apt-cache policy "${packages[@]}" > "$out/before/apt-policy.txt"
python3 - "${packages[@]}" > "$out/before/origins.tsv" <<'PY'
import sys
import apt

cache = apt.Cache()
for name in sys.argv[1:]:
    installed = cache[name].installed
    origins = [o for o in installed.origins if o.trusted and o.origin == "Debian"
               and o.codename in ("trixie", "trixie-updates", "trixie-security")]
    if not origins:
        sys.exit(f"{name} {installed.version} has no trusted Debian 13 archive origin")
    origin = origins[0]
    print(name, installed.version, origin.origin, origin.codename, origin.site, sep="\t")
PY
pass "Installed the Debian 13 archive packages"

# Make real, package-managed conffiles locally modified before the writer runs.
printf '\n# Locally managed Amanda hosts for the upgrade drill\n' >> /etc/amandahosts
printf '\n# Local recovery policy for the upgrade drill\nrestore_by_amanda_user=no\n' >> /etc/amanda-security.conf
printf '\n# Locally maintained xinetd service configuration\n' >> /etc/xinetd.d/amanda
for conffile in /etc/amandahosts /etc/amanda-security.conf /etc/xinetd.d/amanda; do
    original=$(dpkg-query -W -f='${Conffiles}\n' "${packages[@]}" | awk -v path="$conffile" '$1 == path {print $2}')
    [[ $original =~ ^[0-9a-f]{32}$ && $(md5sum "$conffile" | cut -d' ' -f1) != "$original" ]]
done

"$guest/sanity.sh" upgrade-writer
run=$(realpath "$lab/latest")
[[ $run =~ ^/var/lib/amanda-revival/run-[A-Za-z0-9]{8}$ ]]
name=$(cat "$run/config-name")
[[ $name == "Revival-${run##*-}" && $(cat "$run/evidence/result") == PASS ]]
cd "$run"
config=/etc/amanda/$name
state=/var/lib/amanda/$name
logs=/var/log/amanda/$name
src=$run/source
cp evidence/level{0,1}.expected.json "$out/"
pass "Debian wrote and verified the full and level-1 images"

catalog() {
    local snapshot=$1
    am amadmin "$name" find localhost "$src" > "$snapshot/catalog.txt"
    # Retain the dump timestamp and the full media location; ignore only table formatting.
    awk -v disk="$src" '$3 == "localhost" && $4 == disk {
        if (($5 != "0" && $5 != "1") || $8 != ($5 == 0 ? "LAB-01" : "LAB-02") ||
            $9 != 1 || $10 != "1/1" || $11 != "OK") exit 1
        stamp = $1 $2; gsub(/[-:]/, "", stamp)
        if (length(stamp) != 14) exit 1
        print $5, stamp, $3, $4, $6, $7, $8, $9, $10, $11
        seen[$5]++
    } END { if (seen[0] != 1 || seen[1] != 1) exit 1 }' "$snapshot/catalog.txt" |
        sort > "$snapshot/catalog.rows"
}

snapshot() {
    local dest=$1
    # Debian's outgoing prerm updates inetd.conf; record the service separately
    # from Amanda's own conffiles to make that side effect visible.
    if [[ -f /etc/inetd.conf ]]; then
        awk '/^(#<off># |#)?amanda[[:space:]]/' /etc/inetd.conf > "$dest/inetd-amanda.txt"
    else
        : > "$dest/inetd-amanda.txt"
    fi
    cp /etc/xinetd.d/amanda "$dest/xinetd.amanda"
    cp /etc/amandahosts /etc/amanda-security.conf "$config/amanda.conf" "$config/disklist" \
        /var/lib/amanda/amandates "$dest/"
    readlink /var/backups/.amandahosts > "$dest/amandahosts.link"
    stat -c '%a %u %g %n' /etc/amandahosts /etc/amanda-security.conf /etc/xinetd.d/amanda "$config" \
        "$config/amanda.conf" "$config/disklist" /var/lib/amanda/amandates > "$dest/permissions.txt"
    python3 "$guest/manifest.py" "$state" > "$dest/catalog-files.json"
    python3 "$guest/manifest.py" "$logs" > "$dest/log-files.json"
    python3 "$guest/manifest.py" /var/lib/amanda/gnutar-lists > "$dest/gnutar-lists.json"
    python3 "$guest/manifest.py" "$run/tapes" > "$dest/volumes.json"
}

# The corresponding directories must contain real dump history and indexes.
for dir in "$state/curinfo" "$state/index" "$logs" /var/lib/amanda/gnutar-lists; do
    [[ -n $(find "$dir" -type f -size +0c -print -quit) ]]
done
for label in LAB-01 LAB-02; do grep -Fw "$label" "$state/tapelist" >/dev/null; done
awk -v disk="$src" '$1 == disk && $3 > 0 { saved[$2]++ }
    END { exit (!saved[0] || !saved[1]) }' /var/lib/amanda/amandates
catalog "$out/before"
snapshot "$out/before"
# Neither a live source, a staging file nor the previous restore is available to
# the upgraded reader. Keep the disk-list entry as its original catalog key.
rm -r -- source restored holding
rm -- level{0,1}.tar incomplete.tar
install -d -o backup -g backup -m 0750 holding
"$guest/install-debs.sh" upgrade "$artifacts" "$revision" "$arch"
pass "Upgraded in place to the three verified fork packages"

# Compare on-disk state before asking the new reader to open its catalog.
snapshot "$out/after"
if ! cmp -s "$out/before/inetd-amanda.txt" "$out/after/inetd-amanda.txt"; then
    echo "Warning: the Amanda entry in /etc/inetd.conf changed. Compare upgrade/{before,after}/inetd-amanda.txt before relying on remote clients." >&2
fi
for item in amandahosts amanda-security.conf xinetd.amanda amanda.conf disklist amandates amandahosts.link \
            permissions.txt catalog-files.json log-files.json gnutar-lists.json volumes.json; do
    diff -u "$out/before/$item" "$out/after/$item"
done
pass "Amanda conffiles, site configuration, catalog state, indexes, dump history and original volumes survived"
catalog "$out/after"
diff -u "$out/before/catalog.rows" "$out/after/catalog.rows"
pass "The upgraded catalog identifies both original dumps and their volume locations"

mkdir recovered-after-upgrade
while read -r level stamp host disk storage pool label filenum part status; do
    log="$out/fetch-level$level.log"
    am amfetchdump -p "$name" "$host" "$disk" "$stamp" "$level" 2>"$log" |
        tar --extract --listed-incremental=/dev/null --same-owner --same-permissions \
            --directory=recovered-after-upgrade --file=-
    grep -F "Reading label '$label' filenum $filenum" "$log" >/dev/null
    python3 "$guest/manifest.py" recovered-after-upgrade > "$out/level$level.actual.json"
    diff -u "$out/level$level.expected.json" "$out/level$level.actual.json"
    pass "Recovered Debian level $level from $label with the upgraded reader"
done < "$out/after/catalog.rows"
echo PASS > "$out/result"
echo "PASS. Upgrade evidence is in $out."
