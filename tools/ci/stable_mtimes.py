#!/usr/bin/env python3
"""Gives every tracked file (and the generated project) a modification time derived from its content.
A fresh checkout stamps every file 'now', which makes Xcode recompile everything even with a restored
DerivedData cache. With content-based times, only files whose content changed look newer."""
import hashlib, os, subprocess

root = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
files = subprocess.run(["git", "ls-files", "-z"], cwd=root, capture_output=True, check=True).stdout.split(b"\0")
extra = []
for dirpath, _, names in os.walk(os.path.join(root, "NexUtility.xcodeproj")):
    extra += [os.path.join(dirpath, n) for n in names]
for p in ("App/Info.plist", "Extensions/Widget/Info.plist", "Extensions/Share/Info.plist"):
    extra.append(os.path.join(root, p))
count = 0
for f in [os.path.join(root, f.decode()) for f in files if f] + extra:
    try:
        with open(f, "rb") as fh:
            digest = hashlib.sha1(fh.read()).hexdigest()
    except OSError:
        continue
    t = 1_500_000_000 + int(digest[:7], 16)
    os.utime(f, (t, t), follow_symlinks=False)
    count += 1
print(f"stable mtimes: {count} files")
