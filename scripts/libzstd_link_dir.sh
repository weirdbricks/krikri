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

# `ldconfig` lives in /sbin, which non-login shells commonly omit from
# PATH (a gate running build.sh/minitest.sh from such an environment then
# got no LIBRARY_PATH and failed the link with "library not found: zstd").
ldconfig_bin=$(command -v ldconfig 2>/dev/null || true)
if [ -z "$ldconfig_bin" ] && [ -x /sbin/ldconfig ]; then
  ldconfig_bin=/sbin/ldconfig
fi
if [ -z "$ldconfig_bin" ] && [ -x /usr/sbin/ldconfig ]; then
  ldconfig_bin=/usr/sbin/ldconfig
fi
found=$({ [ -n "$ldconfig_bin" ] && "$ldconfig_bin" -p 2>/dev/null || true; } | awk '/libzstd\.so\.1 .*=>/ {print $NF; exit}')
[ -n "$found" ] && [ -e "$found" ] || exit 0

dir="${KRIKRI_ZSTD_LINK_DIR:-${XDG_CACHE_HOME:-$HOME/.cache}/krikri-zstd-link}"
mkdir -p "$dir"
ln -sfn "$found" "$dir/libzstd.so"
printf '%s\n' "$dir"
