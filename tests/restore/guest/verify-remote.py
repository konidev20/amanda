#!/usr/bin/env python3
"""Check the NOOP advertisement and the remote amgtar selfcheck of the requested disk."""
import json
import re
import sys
from pathlib import Path

dle = sys.argv[1]
noop, marker, report = sys.stdin.read().partition("MESSAGE JSON\n")
features = re.fullmatch(r"OPTIONS features=((?:[0-9a-f]{2})+);", noop.strip())
if not features:
    sys.exit(f"Missing remote NOOP feature advertisement: {noop.strip()}")
if len(sys.argv) == 3 and Path(sys.argv[2]).read_text().strip() != noop.strip():
    sys.exit("Remote NOOP feature bitmap differs from the recipient's local advertisement")
print(f"PASS: remote NOOP advertises {features[1]}")
if not marker:
    sys.exit("Missing structured selfcheck reply")
# Amanda delimits JSON message objects with commas on this service.
messages = json.loads("[" + report + "]")
for message in messages:
    if message.get("severity", "").lower() not in {"info", "success"}:
        sys.exit(f"Remote selfcheck reported {message}")
if not any(m.get("process") == "selfcheck" and m.get("features") == features[1] for m in messages):
    sys.exit("Remote NOOP and selfcheck feature advertisements disagree")
if not any(m.get("process") == "amgtar" and m.get("disk") == dle for m in messages):
    sys.exit(f"Remote amgtar did not check {dle}")
print(f"PASS: {len(messages)} successful remote selfcheck messages, including amgtar for {dle}")
