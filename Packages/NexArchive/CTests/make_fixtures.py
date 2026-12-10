#!/usr/bin/env python3
"""Builds the generated fixtures for ctest.c into the folder given as argv[1]."""
import io, os, sys, tarfile, zipfile

out = sys.argv[1]
os.makedirs(out, exist_ok=True)

# Path traversal and absolute paths (zip)
with zipfile.ZipFile(os.path.join(out, "traversal.zip"), "w") as z:
    z.writestr("../evil.txt", "evil")
    z.writestr("/abs.txt", "abs")
    z.writestr("ok/../../escape.txt", "escape")
    z.writestr("good/fine.txt", "fine")
    z.writestr("C:\\windows\\style.txt", "win")

# Symlink tricks (tar): a link to /etc, then a file "through" it, and a link that stays inside
with tarfile.open(os.path.join(out, "links.tar"), "w") as t:
    def add_link(name, target):
        i = tarfile.TarInfo(name); i.type = tarfile.SYMTYPE; i.linkname = target; t.addfile(i)
    def add_file(name, data):
        i = tarfile.TarInfo(name); i.size = len(data); t.addfile(i, io.BytesIO(data))
    add_link("outside", "/tmp")
    add_file("outside/pwned.txt", b"pwned")
    add_link("up", "../../..")
    add_file("dir/real.txt", b"real")
    add_link("dir/inside", "real.txt")
    i = tarfile.TarInfo("dir/hard.txt"); i.type = tarfile.LNKTYPE; i.linkname = "dir/real.txt"; t.addfile(i)

# Zip bomb: 300 MB of zeros, deflated
with zipfile.ZipFile(os.path.join(out, "bomb.zip"), "w", zipfile.ZIP_DEFLATED) as z:
    with z.open("zeros.bin", "w", force_zip64=True) as f:
        chunk = bytes(1 << 20)
        for _ in range(300):
            f.write(chunk)

# CP437 names without the UTF-8 flag (Python stores cp437 when it can)
with zipfile.ZipFile(os.path.join(out, "cp437.zip"), "w") as z:
    z.writestr("café.txt", "x")

# Shift-JIS names without the UTF-8 flag (old Japanese zips)
buf = io.BytesIO()
with zipfile.ZipFile(buf, "w") as z:
    z.writestr("AAAA.txt", "jp")
data = bytearray(buf.getvalue())
sjis = "日本.txt".encode("shift_jis")
assert len(sjis) == 8
data = data.replace(b"AAAA.txt", sjis)
open(os.path.join(out, "sjis.zip"), "wb").write(data)

# A damaged zip: flip a byte in the middle of the stored data of the second file
with zipfile.ZipFile(os.path.join(out, "crc.zip"), "w", zipfile.ZIP_STORED) as z:
    z.writestr("first.txt", "A" * 1000)
    z.writestr("second.txt", "B" * 1000)
    z.writestr("third.txt", "C" * 1000)
d = bytearray(open(os.path.join(out, "crc.zip"), "rb").read())
i = d.find(b"B" * 100)
d[i + 50] = ord("X")
open(os.path.join(out, "crc.zip"), "wb").write(d)

# A zip whose central directory is cut off (for repair)
with zipfile.ZipFile(os.path.join(out, "full.zip"), "w", zipfile.ZIP_DEFLATED) as z:
    for n in range(5):
        z.writestr(f"file{n}.txt", f"content {n} " * 200)
full = open(os.path.join(out, "full.zip"), "rb").read()
cd = full.rfind(b"PK\x01\x02", 0, full.find(b"PK\x05\x06"))
first_cd = full.find(b"PK\x01\x02")
open(os.path.join(out, "broken_cd.zip"), "wb").write(full[: first_cd + 10])

# Not an archive
open(os.path.join(out, "plain.txt"), "w").write("hello, I am not an archive\n" * 10)
print("fixtures ready")
