#!/bin/sh
# Builds proot and its loader from the sources next to this script.
#
#   build.sh <output dir>
#
# CC, AR and STRIP choose the toolchain; Gradle passes the NDK's. The results
# are programs, but they carry library names because Android only unpacks
# lib*.so, and only that directory may hold files an app is allowed to run.
set -eu
here=$(cd "$(dirname "$0")/src/main/cpp" && pwd)
mkdir -p "$1"
out=$(cd "$1" && pwd)
: "${CC:=cc}" "${AR:=ar}" "${STRIP:=strip}" "${READELF:=readelf}"
export CC STRIP

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cp -r "$here/proot/src" "$work/src"
"$CC" -O2 -D_GNU_SOURCE -I"$here/talloc" -c "$here/talloc/talloc.c" -o "$work/talloc.o"
"$AR" rcs "$work/libtalloc.a" "$work/talloc.o"

# The environment is 64-bit only.
sed -i '/#define HAS_LOADER_32BIT/d' "$work/src/arch.h"

# mawk, the usual awk, has no strtonum(): take the offset with the shell.
cat > "$work/loader-info.sh" <<'END'
address() { "$READELF" -s "$1" | while read -r _ value _ _ _ _ _ name; do [ "$name" = "$2" ] && echo "0x$value" && break; done; }
echo "#include <unistd.h>"
echo "const ssize_t offset_to_pokedata_workaround=$(($(address "$1" pokedata_workaround) - $(address "$1" _start)));"
END
export READELF work
sed -i 's|^\treadelf -s .*|\tsh "$$work/loader-info.sh" $< > $@|' "$work/src/GNUmakefile"

# 16 KB pages: required by newer phones. The loader path below is never used,
# the app always sets PROOT_LOADER.
cd "$work/src"
make -s proot V=1 GIT=false PROOT_UNBUNDLE_LOADER=/nonexistent \
  CPPFLAGS="-D_FILE_OFFSET_BITS=64 -D_GNU_SOURCE -I. -I$work/src/ -I$here/talloc" \
  LDFLAGS="-L$work -ltalloc -Wl,-z,noexecstack -Wl,-z,max-page-size=16384"
"$STRIP" -o "$out/libproot.so" proot
"$STRIP" -o "$out/libproot-loader.so" loader/loader
