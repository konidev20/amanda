#!/bin/bash
# Run inside a disposable Debian-family guest with the backup user and Debian paths.
set -Eeuo pipefail
export LC_ALL=C PATH=/usr/sbin:/usr/bin:/sbin:/bin
mode=${1:?Specify distro, upgrade-writer, candidate, packaged or source}
case "$mode" in distro|upgrade-writer|candidate|packaged|source) ;; *) exit 2;; esac
[[ $EUID = 0 ]] || { echo "Run inside the lab VM as root" >&2; exit 2; }
lab=/var/lib/amanda-revival
install -d -m 0755 "$lab"
run=$(mktemp -d "$lab/run-XXXXXXXX")
chmod 0755 "$run"
name=Revival-${run##*-}
config=/etc/amanda/$name
src=$run/source
oracle=$(readlink -f "$(dirname "$0")/manifest.py")
mkdir "$config" "$run/evidence"
chmod 0755 "$config" "$run/evidence"
printf '%s\n' "$name" > "$run/config-name"
ln -sfT "$run" "$lab/latest"
exec > >(tee "$run/evidence/sanity.log") 2>&1
step=initialization
trap 'rc=$?; if ((rc)); then echo "FAIL ($rc) at $step in $run" >&2; fi' EXIT
check() { step=$1; echo "---- $step"; }
pass() { printf 'PASS\t%s\n' "$step" | tee -a "$run/evidence/checks.tsv"; }
am() { timeout -k 10 240 runuser -u backup -- "$@" </dev/null; }
# Work in a directory the dump user can traverse.
cd "$run"
check "Guest and package provenance"
{
  date -u
  uname -srm
  cat /etc/os-release
  echo "mode=$mode"
  dpkg --print-architecture
  if [[ "$mode" = source || "$mode" = packaged ]]; then printf 'source_rev=%s\n' "${AMANDA_SOURCE_SHA:?missing source revision}"; fi
  if [[ "$mode" != source ]]; then dpkg-query -W -f='${Package}\t${Version}\t${Architecture}\n' amanda-server amanda-common amanda-client; fi
  amadmin --version
  sha256sum "$(command -v amadmin)" "$(command -v amdump)" "$(command -v amfetchdump)"
} > evidence/environment.txt
if [[ "$mode" = candidate ]]; then cp "$lab/artifacts.sha256" evidence/; fi
if [[ "$mode" = packaged ]]; then cp -a "$lab/package-verification" evidence/; fi
pass
check "Seed real files and independent expected manifest"
install -d -m 0755 "$src/nested dir" "$src/empty dir"
printf 'Amanda fixture generation 0\n' > "$src/nested dir/notes.txt"
printf 'removed in generation 1\n' > "$src/remove-me"
printf 'renamed in generation 1\n' > "$src/old name"
: > "$src/zero bytes"
printf 'unicode name\n' > "$src/café"
dd if=/dev/urandom of="$src/nested dir/binary" bs=1M count=2 status=none
chmod 0640 "$src/nested dir/binary"
ln "$src/nested dir/binary" "$src/same binary"
ln -s "nested dir/notes.txt" "$src/link"
chown -R backup:backup "$src"
python3 "$oracle" "$src" > evidence/level0.expected.json
pass
check "Create local-auth DLE, two-slot disk changer and holding disk"
state=$run/state
info=$run/info
index=$run/index
log=$run/log
if [[ $mode == upgrade-writer ]]; then
    state=/var/lib/amanda/$name
    info=$state/curinfo
    index=$state/index
    log=/var/log/amanda/$name
fi
install -d -o backup -g backup -m 0750 "$run"/{tapes,tapes/slot1,tapes/slot2,holding} "$state" "$info" "$index" "$log"
cat > "$config/amanda.conf" <<CONF
org "Amanda revival lab"
dumpuser "backup"
mailto ""
dumpcycle 7 days
runspercycle 1
inparallel 1
tapecycle 2 tapes
runtapes 1
define policy $name {
  retention-tapes 2
}
labelstr "^LAB-[0-9][0-9]$"
tapetype LAB-TAPE
tpchanger "chg-disk:$run/tapes"
tapelist "$state/tapelist"
infofile "$info"
logdir "$log"
indexdir "$index"
holdingdisk hd {
  directory "$run/holding"
  use 32 MB
  chunksize 8 MB
}
define tapetype LAB-TAPE {
  length 64 MB
  filemark 4 KB
}
define application-tool lab-gtar {
  plugin "amgtar"
}
define dumptype lab-local {
  program "APPLICATION"
  application "lab-gtar"
  auth "local"
  compress none
  index yes
  record yes
}
CONF
printf 'localhost %s lab-local\n' "$src" > "$config/disklist"
chmod 0644 "$config/amanda.conf" "$config/disklist"
# Some releases store writable state relative to the configuration directory.
chown backup:backup "$config"
am amlabel "$name" LAB-01 slot 1
am amlabel "$name" LAB-02 slot 2
am amtape "$name" inventory | tee evidence/inventory.txt
grep -q 'LAB-01' evidence/inventory.txt
grep -q 'LAB-02' evidence/inventory.txt
pass
check "Validate server, storage and client with amcheck"
am amcheck "$name" 2>&1 | tee evidence/amcheck.txt
if grep -E "^ERROR:" evidence/amcheck.txt; then exit 1; fi
pass
dump_and_fetch() {
    local level=$1
    check "Run level $level and validate cataloged media"
    am amdump "$name"
    am amadmin "$name" find | tee "evidence/catalog-after-$level.txt"
    am amcheckdump "$name" | tee "evidence/validate-$level.txt"
    grep -F "Validating image localhost:$src dumped " "evidence/validate-$level.txt" | grep -E " level ${level}$" >/dev/null
    # This lab has exactly one dump per level. Refuse an empty or ambiguous fetch.
    am amfetchdump -p "$name" localhost "$src" '*' "$level" > "$run/level$level.tar"
    tar -tf "$run/level$level.tar" > "evidence/level$level.members"
    [[ -s "evidence/level$level.members" ]]
    pass
}
check "Request a full backup"
am amadmin "$name" force localhost "$src"
pass
dump_and_fetch 0
check "Restore level zero and verify paths, bytes, types, ownership, modes and links"
mkdir "$run/restored"
tar --extract --file "$run/level0.tar" --listed-incremental=/dev/null --same-owner --same-permissions -C "$run/restored"
python3 "$oracle" "$run/restored" > evidence/level0.actual.json
diff -u evidence/level0.{expected,actual}.json
pass
check "Change, rename, delete and add files, then request a level one"
sleep 2 # Separate the snapshot timestamps used by GNU tar.
printf 'generation 1\n' >> "$src/nested dir/notes.txt"
rm "$src/remove-me"
mv "$src/old name" "$src/new name"
printf 'added after full backup\n' > "$src/new file"
chown backup:backup "$src/new file"
python3 "$oracle" "$src" > evidence/level1.expected.json
if cmp -s evidence/level{0,1}.expected.json; then echo "Fixture generation did not change" >&2; exit 1; fi
am amadmin "$name" force-level-1 localhost "$src"
pass
dump_and_fetch 1
check "Apply incremental to the full restore and verify final tree including deletions"
tar --extract --file "$run/level1.tar" --listed-incremental=/dev/null --same-owner --same-permissions -C "$run/restored"
python3 "$oracle" "$run/restored" > evidence/level1.actual.json
diff -u evidence/level1.{expected,actual}.json
pass
check "Truncated copy fails archive validation"
# Cut the stream in the middle of a regular member; keep both original tapes.
python3 - "$run/level0.tar" "$run/incomplete.tar" <<'PY'
import sys
import tarfile
from pathlib import Path
with tarfile.open(sys.argv[1], "r:") as archive:
    member = next(m for m in archive if m.isfile() and m.size > 1024)
with open(sys.argv[1], "rb") as src:
    Path(sys.argv[2]).write_bytes(src.read(member.offset_data + member.size // 2))
PY
if tar -tf "$run/incomplete.tar" > evidence/truncated.log 2>&1; then echo "Truncated archive unexpectedly parsed" >&2; exit 1; fi
pass
check "Recovery oracle detects changed bytes"
printf 'tampered\n' >> "$run/restored/new file"
python3 "$oracle" "$run/restored" > evidence/tampered.json
if cmp -s evidence/level1.expected.json evidence/tampered.json; then echo "Oracle missed changed bytes" >&2; exit 1; fi
# Put the verified restore back for subsequent learning exercises.
cp --preserve=all "$src/new file" "$run/restored/new file"
python3 "$oracle" "$run/restored" | diff -u evidence/level1.expected.json -
pass
echo PASS > evidence/result
echo "PASS. Config $name. Inspect $run/evidence."
