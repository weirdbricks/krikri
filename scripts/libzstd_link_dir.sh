#!/bin/sh
# Prints a directory holding a libzstd.so linker name when this host only
# ships the versioned runtime library (libzstd.so.1) and no libzstd-dev
# symlink. openrsync-crystal-core's compression code carries @[Link("zstd")],
# so the controller link (and the test binary) needs -lzstd to resolve.
set -eu

resolved=$(cc -print-file-name=libzstd.so 2>/dev/null || true)
if [ -n "$resolved" ] && [ "$resolved" != "libzstd.so" ] && [ -e "$resolved" ]; then
  exit 0
fi

found=$({ ldconfig -p 2>/dev/null || true; } | awk '/libzstd\.so\.1 .*=>/ {print $NF; exit}')
[ -n "$found" ] && [ -e "$found" ] || exit 0

dir="${KRIKRI_ZSTD_LINK_DIR:-${XDG_CACHE_HOME:-$HOME/.cache}/krikri-zstd-link}"
mkdir -p "$dir"
ln -sfn "$found" "$dir/libzstd.so"
printf '%s\n' "$dir"
