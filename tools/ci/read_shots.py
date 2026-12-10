#!/usr/bin/env python3
"""Extracts the UI tour screenshots that tools/ci/test.sh prints into the job log.
usage: read_shots.py <job log> <output dir>"""
import base64, os, re, sys

log, out = sys.argv[1], sys.argv[2]
os.makedirs(out, exist_ok=True)
name = None
count = 0
for line in open(log, encoding="utf-8", errors="replace"):
    line = re.sub(r"^\S+Z ", "", line.rstrip("\n"))
    if line.startswith("NEXSHOT END"):
        name = None
    elif line.startswith("NEXSHOT "):
        name = line[8:].strip()
    elif name and line:
        with open(os.path.join(out, name + ".jpg"), "wb") as f:
            f.write(base64.b64decode(line))
        count += 1
print(f"{count} screenshots in {out}")
