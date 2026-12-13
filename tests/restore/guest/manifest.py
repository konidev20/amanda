#!/usr/bin/env python3
"""A recovery oracle for this lab's controlled POSIX fixture."""
import hashlib
import json
import os
import stat
import sys
from pathlib import Path

root = Path(sys.argv[1])
entries = {}
links = {}
for path in sorted(root.rglob("*")):
    name = path.relative_to(root).as_posix()
    info = path.lstat()
    item = {"mode": stat.S_IMODE(info.st_mode), "uid": info.st_uid, "gid": info.st_gid}
    if stat.S_ISREG(info.st_mode):
        key = (info.st_dev, info.st_ino)
        item.update(kind="file", size=info.st_size, sha256=hashlib.sha256(path.read_bytes()).hexdigest())
        if info.st_nlink > 1:
            item["hardlink_group"] = links.setdefault(key, name)
    elif stat.S_ISDIR(info.st_mode):
        item["kind"] = "dir"
    elif stat.S_ISLNK(info.st_mode):
        item.update(kind="symlink", target=os.readlink(path))
    else:
        sys.exit(f"Unexpected file type in fixture: {name!r}")
    entries[name] = item
print(json.dumps(entries, sort_keys=True, indent=2, ensure_ascii=True))
