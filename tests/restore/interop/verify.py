#!/usr/bin/env python3
import json
import re
import sys
from pathlib import Path

expected, reply = [Path(p).read_text() for p in sys.argv[1:3]]
extract = re.compile(r"^OPTIONS features=([0-9a-f]+);", re.M)
advertised = extract.search(expected)
remote = extract.search(reply)
if not advertised or not remote or advertised[1] != remote[1]:
    sys.exit("Remote NOOP feature bitmap differs from the recipient's local advertisement")
print("PASS: remote NOOP advertises the recipient's feature bitmap " + remote[1])
marker = "MESSAGE JSON\n"
if marker not in reply:
    sys.exit("Missing structured selfcheck reply")
# Amanda delimits JSON message objects with commas on this service.
messages = json.loads("[" + reply.split(marker, 1)[1] + "]")
if not isinstance(messages, list) or not messages:
    sys.exit("Empty selfcheck message list")
if any(m.get("severity", "").lower() not in {"info", "success"} for m in messages):
    sys.exit("Selfcheck reported a non-success message")
if not any(sys.argv[3] + "/dle" in str(m) for m in messages):
    sys.exit("Selfcheck did not identify the disposable remote DLE")
print(f"PASS: {len(messages)} successful remote selfcheck messages, including the requested DLE")
