#!/bin/bash
# Re-vendors the archive libraries into Sources/C*. Needs network access to GitHub.
#   Packages/NexArchive/vendor/update.sh            (VENDOR_SRC=<dir> reuses existing clones)
# Versions are pinned below. Files NexUtility wrote itself (config.h, module maps, nex_* glue, header shims)
# are kept; the PLzma patch is re-applied. Afterwards: make -C Packages/NexArchive/CTests test linkcheck
set -euo pipefail
LIBARCHIVE=v3.8.9   # BSD-2       https://github.com/libarchive/libarchive
XZ=v5.6.3           # 0BSD        https://github.com/tukaani-project/xz
ZSTD=v1.5.7         # BSD-3       https://github.com/facebook/zstd
LZ4=v1.10.0         # BSD-2       https://github.com/lz4/lz4
PLZMA=1.6.2         # MIT + LZMA SDK (public domain)  https://github.com/OlehKulykov/PLzmaSDK
UNRAR=master        # UnRAR license (extract only)    https://github.com/pmachapman/unrar (mirror of rarlab unrarsrc)

PKG="$(cd "$(dirname "$0")/.." && pwd)"
S="$PKG/Sources"
SRC="${VENDOR_SRC:-$(mktemp -d)}"
KEEP="$(mktemp -d)"
get() { [ -d "$SRC/$1" ] || git clone -q --depth 1 --branch "$3" "https://github.com/$2" "$SRC/$1"; }
get libarchive libarchive/libarchive $LIBARCHIVE
get xz tukaani-project/xz $XZ
get zstd facebook/zstd $ZSTD
get lz4 lz4/lz4 $LZ4
get PLzmaSDK OlehKulykov/PLzmaSDK $PLZMA
get unrar pmachapman/unrar $UNRAR

# Our own files survive the refresh.
OURS=(CArchive/config.h CArchive/nex_no_fork.c CLzma/config.h CUnrar/src/nex_unrar.cpp CUnrar/include/nex_unrar.h
      CZstd/zstd.h CZstd/zstd_errors.h CZstd/zdict.h CPLzma/libplzma.h)
for d in CArchive CLzma CZstd CLz4 CPLzma CUnrar; do OURS+=("$d/include/module.modulemap"); done
for f in "${OURS[@]}"; do [ -f "$S/$f" ] && { mkdir -p "$KEEP/$(dirname "$f")"; cp "$S/$f" "$KEEP/$f"; }; done

# zstd: common + compress + decompress, no asm (C fallback), no legacy/dictBuilder
rm -rf "$S/CZstd"; mkdir -p "$S/CZstd/include"
cp -R "$SRC/zstd/lib/common" "$SRC/zstd/lib/compress" "$SRC/zstd/lib/decompress" "$S/CZstd/"
rm -f "$S/CZstd/decompress/"*.S
cp "$SRC/zstd/lib/zstd.h" "$SRC/zstd/lib/zstd_errors.h" "$SRC/zstd/lib/zdict.h" "$S/CZstd/include/"
cp "$SRC/zstd/LICENSE" "$S/CZstd/LICENSE"

# lz4
rm -rf "$S/CLz4"; mkdir -p "$S/CLz4/include"
cp "$SRC/lz4/lib/"{lz4.c,lz4hc.c,lz4frame.c,xxhash.c,xxhash.h} "$S/CLz4/"
cp "$SRC/lz4/lib/"{lz4.h,lz4hc.h,lz4frame.h} "$S/CLz4/include/"
cp "$SRC/lz4/lib/LICENSE" "$S/CLz4/LICENSE"

# xz (liblzma) + the two tuklib files it needs
rm -rf "$S/CLzma"; mkdir -p "$S/CLzma/include" "$S/CLzma/tuklib"
cp -R "$SRC/xz/src/liblzma/"{common,check,lz,lzma,rangecoder,delta,simple} "$S/CLzma/"
cp "$SRC/xz/src/common/"*.h "$SRC/xz/src/common/tuklib_physmem.c" "$SRC/xz/src/common/tuklib_cpucores.c" "$S/CLzma/tuklib/"
cp -R "$SRC/xz/src/liblzma/api/"* "$S/CLzma/include/"
find "$S/CLzma" \( -name "Makefile*" -o -name "*.in" -o -name "*.map" -o -name "*.rc" \) -delete
rm -f "$S/CLzma/check/"*tablegen.c "$S/CLzma/lz/"*tablegen* "$S/CLzma/lzma/fastpos_tablegen.c" "$S/CLzma/rangecoder/price_tablegen.c"
rm -f "$S/CLzma/check/crc32_small.c" "$S/CLzma/check/crc64_small.c"
cp "$SRC/xz/COPYING.0BSD" "$S/CLzma/LICENSE"

# libarchive (Windows/ACL/standard-lookup files dropped; disk read/write excluded in Package.swift)
rm -rf "$S/CArchive"; mkdir -p "$S/CArchive/include"
cp "$SRC/libarchive/libarchive/"*.c "$SRC/libarchive/libarchive/"*.h "$S/CArchive/"
mv "$S/CArchive/archive.h" "$S/CArchive/archive_entry.h" "$S/CArchive/include/"
rm -f "$S/CArchive/"*windows* "$S/CArchive/archive_disk_acl_"*.c "$S/CArchive/config_freebsd.h"
cp "$SRC/libarchive/COPYING" "$S/CArchive/LICENSE"

# PLzmaSDK (7-Zip engine). Its sources include "../libplzma.h(pp)", hence src/ + the headers one level up.
rm -rf "$S/CPLzma"; mkdir -p "$S/CPLzma/include" "$S/CPLzma/src"
cp -R "$SRC/PLzmaSDK/src/"* "$S/CPLzma/src/"
rm -rf "$S/CPLzma/src/Asm" "$S/CPLzma/src/include"
cp "$SRC/PLzmaSDK/libplzma.h" "$S/CPLzma/include/libplzma.h"
cp "$SRC/PLzmaSDK/libplzma.hpp" "$S/CPLzma/libplzma.hpp"
cp "$SRC/PLzmaSDK/LICENSE" "$S/CPLzma/LICENSE"
(cd "$S/CPLzma/src" && patch -p1 -s < "$PKG/vendor/plzma.patch")

# UnRAR: Package.swift compiles the files of its makefile's library build; the rest are #included by them.
rm -rf "$S/CUnrar"; mkdir -p "$S/CUnrar/src" "$S/CUnrar/include"
cp "$SRC/unrar/"*.cpp "$SRC/unrar/"*.hpp "$S/CUnrar/src/"
cp "$SRC/unrar/license.txt" "$S/CUnrar/LICENSE.txt"

for f in "${OURS[@]}"; do [ -f "$KEEP/$f" ] && { mkdir -p "$S/$(dirname "$f")"; cp "$KEEP/$f" "$S/$f"; }; done
rm -rf "$KEEP"
echo "Vendored into $S. Check the Package.swift source lists still match, then run the C tests."
