#!/bin/bash
# krikri - Build Script
# Fast, Ansible-compatible automation tool

# Force byte-wise collation for every glob/sort below: plugin discovery
# comes from `plugins/*.cr` and the fat binary splices sources in that
# order, so a locale-dependent sort (macOS runners default to something
# other than C) changes the splice order. That order is load-bearing -
# a plugin whose `require`s live only in a sibling spliced earlier
# compiles only by that accident (apt_repository's `include
# AptLockRetry` failed exactly this way on macOS x86_64). Each plugin
# now requires what it uses itself, but the deterministic order stays
# so the generated file and fat binary are identical across runner
# OSes and locales.
export LC_ALL=C

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m' # No Color

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Configuration
OUTPUT_DIR="bin"
PLUGINS_DIR="$OUTPUT_DIR/plugins"
CACHE_ROOT=".crystal-build-cache"
BUILD_MODE="debug"
STATIC=false
FORCE=false
STATIC_PODMAN=false
# bin/differential_fuzz is a dev-only evaluator sweep tool (see
# src/krikri/differential_fuzz/); nothing shipped links it, so it is
# opt-in via --differential-fuzz rather than built on every ./build.sh.
BUILD_FUZZ=false
TLS_BACKEND_FLAG=""

# Build provenance self-report: the binaries record how they were built
# at compile time and answer it via `--build-details` (see
# Krikri.build_details_json in src/krikri/version.cr). This replaces the
# old bin/.build-stamp sidecar, which is deprecated: a file can be
# absent, stale or edited apart from bin/, while the binary cannot lie
# about itself. A leftover stamp from a pre-self-report build is removed
# at the end of a successful build.

# binary_linkage: print "yes" if the given ELF binary is statically
# linked, "no" if dynamically linked, "" if file(1) is unavailable or
# its output is unrecognized. Callers must treat "" as "can't tell -
# trust the self-report", never as a mismatch on its own.
binary_linkage() {
    command -v file &> /dev/null || { echo ""; return; }
    local out
    out=$(file -b "$1" 2>/dev/null) || { echo ""; return; }
    case "$out" in
        *"statically linked"*|*"static-pie linked"*) echo "yes" ;;
        *"dynamically linked"*) echo "no" ;;
        *) echo "" ;;
    esac
}

# binary_build_flavor: the debug/release mode the given binary was
# compiled as, from its own --version output (Krikri.version_info's
# `Build: release|debug` line). The mtime checks below only ever answer
# "is this binary older than its sources", so switching BUILD_MODE with
# no source edits looked "up to date" and silently kept serving the OLD
# flavor's binary; the binary's own report is the ground truth for what
# it was actually compiled as.
binary_build_flavor() {
    local binary="$1"
    "$binary" --version 2>/dev/null | awk '/^Build: /{print $2; exit}'
}

# binary_build_details: the given binary's full build provenance as one
# compact JSON line (version, commit, flavor, linkage, TLS backend,
# compiler tag, extra flags). Empty when the binary is missing, predates
# the flag, or refuses to run - callers must treat empty as "can't
# tell", never as a mismatch on its own. A pre-self-report binary
# answers `--build-details` with OptionParser's "Error: Invalid option"
# on STDOUT (the CLI's invalid-option rescue prints there), so only
# output that actually starts a JSON object counts as a self-report.
binary_build_details() {
    local binary="$1" out
    [ -x "$binary" ] || return 0
    out=$("$binary" --build-details 2>/dev/null || true)
    case "$out" in
        "{"*) printf '%s' "$out" ;;
        *) return 0 ;;
    esac
}

# detail_field: one string field out of a build-details JSON line. The
# JSON is emitted by Krikri.build_details_json as a single compact line
# whose values never contain quotes, so a sed extract is exact.
detail_field() {
    printf '%s' "$2" | sed -n "s/.*\"$1\":\"\([^\"]*\)\".*/\1/p"
}

# GNU vs BSD coreutils/binutils: macOS ships BSD stat/strip, which take
# different flags than the GNU ones Linux uses. --strip-unneeded and
# stat -c are GNU-only; strip -S -x and stat -f are the closest BSD
# equivalents (strip -S drops debug symbols, -x drops non-global ones -
# BSD strip has no single flag that also drops the static .symtab the
# way --strip-unneeded does on GNU, so the macOS binaries end up
# slightly less aggressively stripped, but still far smaller than
# unstripped).
STAT_SIZE_FLAG="-c %s"
STAT_INODE_FLAG="-c %i"
STRIP_FLAGS="--strip-unneeded"
IS_DARWIN=false
if [[ "$(uname -s)" == "Darwin" ]]; then
    STAT_SIZE_FLAG="-f %z"
    STAT_INODE_FLAG="-f %i"
    STRIP_FLAGS="-S -x"
    IS_DARWIN=true
fi

# Parse arguments
while [[ $# -gt 0 ]]; do
    case $1 in
        --release)
            BUILD_MODE="release"
            shift
            ;;
        --debug)
            BUILD_MODE="debug"
            shift
            ;;
        --static)
            STATIC=true
            shift
            ;;
        --force)
            FORCE=true
            shift
            ;;
        --static-podman)
            STATIC_PODMAN=true
            shift
            ;;
        --differential-fuzz)
            BUILD_FUZZ=true
            shift
            ;;
        --beryl)
            if [ -n "$TLS_BACKEND_FLAG" ] && [ "$TLS_BACKEND_FLAG" != "-Duse_beryl" ]; then
                echo -e "${RED}--beryl and --openssl are mutually exclusive${NC}"
                exit 1
            fi
            TLS_BACKEND_FLAG="-Duse_beryl"
            shift
            ;;
        --openssl)
            if [ -n "$TLS_BACKEND_FLAG" ] && [ "$TLS_BACKEND_FLAG" != "-Duse_openssl" ]; then
                echo -e "${RED}--beryl and --openssl are mutually exclusive${NC}"
                exit 1
            fi
            TLS_BACKEND_FLAG="-Duse_openssl"
            shift
            ;;
        --no-differential-fuzz)
            # Kept for compatibility with existing scripts/notes: the
            # tool is already off by default.
            BUILD_FUZZ=false
            shift
            ;;
        --clean)
            echo -e "${YELLOW}🧹 Cleaning build artifacts...${NC}"
            rm -rf "$OUTPUT_DIR" "$CACHE_ROOT"
            echo -e "${GREEN}✅ Clean complete!${NC}"
            exit 0
            ;;
        --help)
            echo "krikri - Build Script"
            echo ""
            echo "Usage: $0 [OPTIONS]"
            echo ""
            echo "Options:"
            echo "  --release  Build with optimizations (slower build, faster runtime; also"
            echo "             passes --no-debug to the compiler and runs strip --strip-unneeded"
            echo "             on every produced binary, cutting each by ~50-70% vs. plain"
            echo "             --release - all debug symbols AND the static symbol table are"
            echo "             removed, so function names will show as '??' in a crash dump"
            echo "             (line numbers / addresses still print, the runtime is fine)"
            echo "  --debug    Build with debug symbols (default, faster build, full"
            echo "             backtraces in crash / test-failure output)"
            echo "  --static   Statically link (passes --static to the compiler). Needs the"
            echo "             musl/Alpine toolchain (e.g. the crystallang/crystal:*-alpine"
            echo "             image) plus Alpine's static dev libs:"
            echo "               pcre2-dev pcre2-static openssl-dev openssl-libs-static"
            echo "               zlib-static bzip2-static xz-static yaml-static"
            echo "               gmp-dev gmp-static libevent-static"
            echo "             (gmp-static is required: Alpine's gmp-dev ships no libgmp.a"
            echo "             and the link fails with 'cannot find -lgmp' without it -"
            echo "             Crystal's Big* types link libgmp). glibc doesn't support"
            echo "             fully static linking the same way. Produces a binary with no"
            echo "             runtime libc version dependency, for distributing across"
            echo "             arbitrary Linux hosts."
            echo "  --force    Ignore all up-to-date checks; rebuild the main executables"
            echo "             and every plugin unconditionally"
            echo "  --static-podman  Perform the static release build the easy way: run this"
            echo "             same script inside docker.io/crystallang/crystal:1.22.3-alpine"
            echo "             via podman (repo mounted at /work, a persistent Crystal cache"
            echo "             at ~/.cache/krikri-static mounted at /cache), installing the"
            echo "             Alpine static libs above first. Implies --release --static,"
            echo "             and adds --force when the stamp says bin/ isn't static."
            echo "  --beryl    Build with the Crimson Knight fork's Beryl TLS backend"
            echo "             (-Duse_beryl; requires a Beryl-default fork, invalid on stock)"
            echo "  --openssl  Build with OpenSSL TLS (-Duse_openssl; default on stock"
            echo "             and OpenSSL-built forks; also selects OpenSSL on a Beryl fork)"
            echo "  --differential-fuzz  Also build bin/differential_fuzz, the dev-only"
            echo "             differential sweep tool for the two Jinja evaluators (off by"
            echo "             default; no shipped binary links it). Its fixed-seed slice"
            echo "             still runs in the normal test suite."
            echo "  --clean    Remove build artifacts"
            echo ""
            echo "Environment:"
            echo "  BUILD_PARALLELISM  Max concurrent crystal builds (default: nproc on EC2, else min(nproc, 8))"
            echo "  CRYSTAL_EXTRA_FLAGS  Extra compiler flags appended to every crystal build"
            echo "                     (e.g. -Duse_pcre2 -Duse_libyaml -Duse_iconv for the fork)"
            echo "  CRYSTAL_CACHE_DIR  Base dir for the per-target compiler caches"
            echo "                     (default: .crystal-build-cache in the repo; set it"
            echo "                     to keep container-build caches out of the repo)"
            echo ""
            echo "  --help     Show this help message"
            echo ""
            echo "Examples:"
            echo "  $0              # Build in debug mode (default)"
            echo "  $0 --release    # Build in release mode (optimized + stripped)"
            echo "  $0 --release --static  # Static release build (needs Alpine toolchain)"
            echo "  $0 --static-podman     # Same, via podman in the Alpine Crystal image"
            echo "  $0 --force      # Rebuild everything, ignoring up-to-date checks"
            echo "  $0 --clean      # Clean build artifacts"
            exit 0
            ;;
        *)
            echo -e "${RED}Unknown option: $1${NC}"
            exit 1
            ;;
    esac
done

echo -e "${BLUE}╔════════════════════════════════════════╗${NC}"
echo -e "${BLUE}║         krikri - Build System          ║${NC}"
echo -e "${BLUE}╚════════════════════════════════════════╝${NC}"
echo ""

# Ensure we're in the project root directory
if [ ! -f "krikri-playbook.cr" ]; then
    echo -e "${RED}❌ Error: krikri-playbook.cr not found!${NC}"
    echo ""
    echo -e "${YELLOW}Please run this script from the project root directory:${NC}"
    echo -e "${BLUE}  cd /path/to/krikri-playbook${NC}"
    echo -e "${BLUE}  ./build.sh${NC}"
    echo ""
    exit 1
fi

# Host compile lock, taken by a build.sh that is about to run crystal (see
# AGENTS.md, "One compile-or-suite at a time"). Lazy and once per process: the
# first call takes it, later calls return. launch_bg calls it before it starts
# any background compile, so an up-to-date no-op build never waits for it.
# Callers that already hold the lock and run build.sh (scripts/minitest.sh's
# run_build_sh, krikri-role-tester's gate) set KRIKRI_COMPILE_LOCK_HELD=1 on
# build.sh's environment only, never exported; this returns at once then, or
# build.sh would deadlock against its own caller. The lock fd (9) is held until
# build.sh and the compiles it backgrounds exit.
take_compile_lock() {
    [ "${KRIKRI_COMPILE_LOCK_HELD:-}" = 1 ] && return 0
    [ "${COMPILE_LOCK_TAKEN:-}" = 1 ] && return 0
    local lock="${KRIKRI_COMPILE_LOCK:-$HOME/.cache/krikri-compile.lock}"
    mkdir -p "$(dirname "$lock")"
    exec 9>"$lock"
    local wait_start=$SECONDS
    if ! flock -n 9; then
        echo "build: another compile or suite run holds $lock - waiting ..." >&2
        flock 9
    fi
    COMPILE_LOCK_TAKEN=1
    local wait=$((SECONDS - wait_start))
    echo "compile-lock wait: ${wait}s"
    echo "compile-lock wait: ${wait}s" >&2
}

# --static-podman: hand the whole build to the Alpine Crystal container.
# Runs here, after the project-root check (the mount below must be the
# repo root) but before the host Crystal check - the point of this flag
# is that the HOST doesn't need a usable static-link toolchain, only
# podman. Rootless podman maps the container's root to the invoking
# user, so the files the inner build writes into the mount stay owned
# by the user, not root.
if [ "$STATIC_PODMAN" = true ]; then
    if ! command -v podman &> /dev/null; then
        echo -e "${RED}❌ podman not found!${NC}"
        exit 1
    fi
    # Persistent cache dir on real disk, NOT /tmp (small tmpfs).
    STATIC_CACHE_DIR="${XDG_CACHE_HOME:-$HOME/.cache}/krikri-static"
    mkdir -p "$STATIC_CACHE_DIR"
    # The inner run is always a static release build. If bin/ currently
    # holds non-static binaries (self-reported flavor/linkage different,
    # or a pre-self-report binary whose --version flavor or file(1)
    # linkage says dynamic), the inner mtime checks would wrongly call
    # them up to date - pass --force so everything is relinked statically.
    INNER_ARGS="--release --static"
    [ -n "$TLS_BACKEND_FLAG" ] && INNER_ARGS="$INNER_ARGS $TLS_BACKEND_FLAG"
    PODMAN_MAIN="$OUTPUT_DIR/krikri-playbook"
    podman_details=$(binary_build_details "$PODMAN_MAIN")
    if [ "$FORCE" = true ] \
        || { [ -n "$podman_details" ] && { [ "$(detail_field flavor "$podman_details")" != "release" ] || [ "$(detail_field linkage "$podman_details")" != "static" ]; }; } \
        || { [ -z "$podman_details" ] && { [ "$(binary_build_flavor "$PODMAN_MAIN")" != "release" ] || [ "$(binary_linkage "$PODMAN_MAIN")" = "no" ]; }; }; then
        INNER_ARGS="$INNER_ARGS --force"
    fi
    PODMAN_IMAGE="docker.io/crystallang/crystal:1.22.3-alpine"
    # gmp-static is required: Alpine's gmp-dev ships no libgmp.a and the
    # link fails with 'cannot find -lgmp' without it (Crystal's Big*
    # types link libgmp).
    CONTAINER_SH="apk add --no-cache bash pcre2-dev pcre2-static openssl-dev openssl-libs-static zlib-static bzip2-static xz-static yaml-static gmp-dev gmp-static libevent-static && ./build.sh $INNER_ARGS"
    # Outer shell must be busybox sh - the bare Alpine Crystal image
    # ships no bash; `apk add bash` below installs it for build.sh
    # itself (which needs bashisms and runs via its own shebang).
    # The inner build compiles in the container, which cannot see the host's
    # lock file, so the host takes it here (not lazily: this path cannot tell
    # up-to-date from stale without running the inner build) and the container
    # is told it is held. fd 9 stays open across exec, so the lock lasts as
    # long as podman does.
    take_compile_lock
    PODMAN_CMD=(podman run --rm -v "$PWD":/work:Z -w /work -v "$STATIC_CACHE_DIR":/cache -e CRYSTAL_CACHE_DIR=/cache -e KRIKRI_COMPILE_LOCK_HELD=1 -e CRYSTAL_EXTRA_FLAGS "$PODMAN_IMAGE" sh -c "$CONTAINER_SH")
    echo -e "${BLUE}🐳 Running:${NC} ${PODMAN_CMD[*]}"
    exec "${PODMAN_CMD[@]}"
fi

# Check for Crystal
if ! command -v crystal &> /dev/null; then
    echo -e "${RED}❌ Crystal not found!${NC}"
    echo "Please install Crystal from: https://crystal-lang.org/install/"
    exit 1
fi

echo -e "${GREEN}✅ Crystal found: $(crystal --version | head -n1)${NC}"
echo ""

# Check for required shards/dependencies
echo -e "${YELLOW}🔍 Checking dependencies...${NC}"

# Check lib/ for staleness against shard.lock: pulling a commit that bumps a
# shard's tag changes shard.lock but not lib/, and building anyway compiles the
# new engine code against the OLD library (round 5466302: the krikri-jinja
# v0.4.33 tag landed with its fix, but lib/ still held v0.4.32, so the round's
# binary re-raised the "'missing' is undefined" else-less-ternary bug the bump
# was supposed to fix).
lib_drift() {
    local drifted="" lock_name="" line lock_ver lib_ver
    while IFS= read -r line; do
        case "$line" in
            "  "*:) lock_name="${line#  }"; lock_name="${lock_name%:}" ;;
            "    version: "*)
                if [ -n "$lock_name" ]; then
                    lock_ver=$(echo "$line" | sed 's/^ *version: *//' | cut -d+ -f1)
                    if [ ! -f "lib/$lock_name/shard.yml" ]; then
                        drifted="$drifted $lock_name(lock $lock_ver, lib missing)"
                    else
                        lib_ver=$(grep -m1 "^version:" "lib/$lock_name/shard.yml" | sed 's/^version: *//')
                        if [ -n "$lock_ver" ] && [ "$lock_ver" != "$lib_ver" ]; then
                            drifted="$drifted $lock_name(lock $lock_ver, lib $lib_ver)"
                        fi
                    fi
                fi
                ;;
        esac
    done < shard.lock
    echo "$drifted"
}

# A missing or stale lib/ is refreshed here rather than failing the build:
# unattended builders (krikri-loop's gates, krikri-role-tester's scheduler)
# never run `shards install` themselves, so a shard bump used to fail every
# build until someone ran it by hand. --frozen installs exactly shard.lock's
# versions and never rewrites the lock. krikri-fix-issues worktrees symlink
# lib/ to the main checkout's, so installs into it serialize on their own
# flock - not the compile lock, which a gate already holds around this script.
DRIFTED=$( [ -d lib ] && lib_drift || echo " lib/ missing")
if [ -n "$DRIFTED" ]; then
    echo -e "${YELLOW}🔄 lib/ out of date:$DRIFTED - running shards install --frozen${NC}"
    # Pinned to $HOME, not XDG_CACHE_HOME (see minitest.sh's compile lock: a launcher's XDG_CACHE_HOME splits host locks).
    shards_lock="$HOME/.cache/krikri-shards.lock"
    mkdir -p "$(dirname "$shards_lock")"
    if ! flock -w 600 "$shards_lock" shards install --frozen; then
        echo -e "${RED}❌ shards install --frozen failed${NC}"
        exit 1
    fi
    DRIFTED=$(lib_drift)
    if [ -n "$DRIFTED" ]; then
        echo -e "${RED}❌ lib/ still differs from shard.lock after shards install:$DRIFTED${NC}"
        exit 1
    fi
fi

echo -e "${GREEN}✅ All dependencies found${NC}"
echo ""

# Create directories
echo -e "${YELLOW}📁 Creating build directories...${NC}"
mkdir -p "$OUTPUT_DIR"
mkdir -p "$PLUGINS_DIR"

# Build flags
if [ "$BUILD_MODE" = "release" ]; then
    # --no-debug: drop the (multi-MB) DWARF debug info the Crystal
    # compiler otherwise embeds even under --release, where the LLVM
    # optimization passes don't otherwise need it. The release-mode
    # strip step below then takes the static .symtab / .strtab on top
    # of any remaining debug symbols. Measured on this tree (Crystal
    # 1.20.3, 0.9.497):
    #   * `krikri-playbook`:        17M (debug) / 11.3M (--release alone)
    #                               -> 5.0M (--no-debug) -> 4.4M (+ strip)
    #   * `.fat-plugin` binary:    15M (debug) -> 4.4M -> 3.9M
    #   * `facts` standalone:      ~5M (debug) -> 1.1M -> 976K
    #   * `debug`/`assert` (largest standalone plugin templates):
    #                               ~12M (debug) -> 3.9M -> 3.6M
    #   * Total `bin/`:             87M (debug) -> 26M (--no-debug)
    #                               -> 24M (+ strip), a 72% reduction
    # The strip uses --strip-unneeded (not just --strip-debug) - the
    # latter only saves ~1KB per binary post --no-debug, vs. ~450KB
    # per binary for --strip-unneeded. See strip_release_binary's own
    # comment for the backtrace tradeoff.
    BUILD_FLAGS="--release --no-debug"
    echo -e "${BLUE}🏗️  Building in RELEASE mode (--release --no-debug + strip --strip-unneeded)${NC}"
else
    BUILD_FLAGS=""
    echo -e "${BLUE}🐛 Building in DEBUG mode${NC}"
fi
if [ "$STATIC" = true ]; then
    BUILD_FLAGS="$BUILD_FLAGS --static"
    echo -e "${BLUE}🔗 Static linking enabled (--static)${NC}"
fi
if [ -n "$TLS_BACKEND_FLAG" ]; then
    BUILD_FLAGS="$BUILD_FLAGS $TLS_BACKEND_FLAG"
    echo -e "${BLUE}🔒 TLS backend: $TLS_BACKEND_FLAG${NC}"
fi
# The Crimson Knight fork defaults to its own Mica regex engine, where any
# pattern with a lookaround (krikri-jinja's bigmath) does not compile at all.
# The project's engine is PCRE2, so a fork build pins the same flags the
# krikri-role-tester harness exports, unless the caller sets the variable
# itself; stock Crystal already defaults to PCRE2 and is left alone.
if crystal build --help 2>/dev/null | grep -- --incremental >/dev/null; then
    CRYSTAL_EXTRA_FLAGS="${CRYSTAL_EXTRA_FLAGS:--Duse_pcre2 -Duse_libyaml -Duse_iconv}"
fi
if [ -n "${CRYSTAL_EXTRA_FLAGS:-}" ]; then
    BUILD_FLAGS="$BUILD_FLAGS $CRYSTAL_EXTRA_FLAGS"
    echo -e "${BLUE}⚙️  Extra Crystal flags: $CRYSTAL_EXTRA_FLAGS${NC}"
fi
echo ""

# Symbol-version compat shim (dynamic Linux builds only): a binary
# linked on a glibc >= 2.38 host binds to the new GLIBC_2.38 symbol
# nodes (libm's fmod, the C23 strtol family) and refuses to start on
# older targets (the Ubuntu 22.04 benchmark-round hosts: "version
# `GLIBC_2.38' not found", round 5230000; Rocky 9 likewise for the
# strtol family, issue #164). scripts/fmod_compat.s defines the
# affected symbols strongly and tail-jumps to the pre-2.38 nodes -
# which is also what Python on the targets runs, so parity is
# preserved, not just compatibility. musl static builds have no symbol
# versioning; macOS has no version nodes.
LINK_SHIM_ARGS=""
if [ "$STATIC" = false ] && [ "$IS_DARWIN" = false ] && [ -f "scripts/fmod_compat.s" ]; then
    SHIM_OBJ="$PWD/$CACHE_ROOT/fmod_compat.o"
    mkdir -p "$CACHE_ROOT"
    if [ ! -f "$SHIM_OBJ" ] || [ "scripts/fmod_compat.s" -nt "$SHIM_OBJ" ]; then
        cc -c scripts/fmod_compat.s -o "$SHIM_OBJ" || { echo -e "${RED}❌ Failed to assemble the fmod shim${NC}"; exit 1; }
    fi
    # The shim tail-jumps to libm's pre-2.38 `fmod` node, so any binary that
    # links it also needs libm. The main executables use math and pull libm in
    # on their own, but a minimal tool (krikri-capture-case) does not, and
    # without an explicit `-lm` the linker fails with an undefined `fmod`.
    LINK_SHIM_ARGS="--link-flags=$SHIM_OBJ --link-flags=-lm"
    BUILD_FLAGS="$BUILD_FLAGS $LINK_SHIM_ARGS"
fi

# The linkage this run asks for, compared against the main binary's
# self-reported `linkage` field (see binary_build_details above).
STATIC_WORD="dynamic"
WANT_STATIC_LINKAGE="no"
if [ "$STATIC" = true ]; then
    STATIC_WORD="static"
    WANT_STATIC_LINKAGE="yes"
fi

# Parallel build cap. The three main executables, the fat plugin
# binary and the standalone plugins are mutually independent
# `crystal build` invocations, so stale ones run concurrently - but
# each release-mode compiler process peaks well over 1GB of RSS, so
# the default outside EC2 is min(nproc, 8) rather than raw nproc: a big
# dev box still saturates its cores on the handful of builds that exist
# here, while a memory-tight CI runner must not be handed unbounded
# parallelism. On EC2 (the workers have the RAM for it), use all cores.
# Override with BUILD_PARALLELISM=<N>.
if [ -n "$BUILD_PARALLELISM" ]; then
    PARALLEL_JOBS="$BUILD_PARALLELISM"
else
    PARALLEL_JOBS=$(nproc 2>/dev/null || echo 4)
    if ! (command -v ec2-metadata >/dev/null 2>&1 &&
          timeout 2 ec2-metadata --instance-id >/dev/null 2>&1); then
        [ "$PARALLEL_JOBS" -gt 8 ] && PARALLEL_JOBS=8
    fi
fi

# Persistent per-target compiler cache dirs, kept warm ACROSS runs.
# This matters enormously for rebuild speed: a release build of the
# main executable is ~107s with a cold CRYSTAL_CACHE_DIR vs ~8s with
# a warm one (the old serial script quietly got that warmth for free
# from the shared ~/.cache/crystal; the parallel plugins never did -
# their mktemp-per-run cache dirs were wiped every single run). The
# cache dir is keyed by build mode, static flag and crystal version so
# toggling any of those can never mix cache entries compiled under a
# different flag set / compiler, and per-TARGET so two concurrent
# builds can never race inside one dir (that's the whole point of the
# isolation - concurrent compilers sharing a cache dir corrupt it).
# Two builds of the SAME target at the same time (two ./build.sh runs
# in one worktree) is still a user error, same as it always was.
# Wiped by --clean, and wiped per-target after any failed build so an
# interrupted/corrupt cache self-heals instead of poisoning the next
# run. An ambient CRYSTAL_CACHE_DIR (e.g. /cache inside the
# --static-podman container) becomes the base the per-target dirs live
# under; unset, the repo-local $CACHE_ROOT is used as before.
CRYSTAL_VERSION_TAG=$(crystal --version 2>/dev/null | grep -oE '[0-9]+(\.[0-9]+)+' | head -1)
# Compiler identity: the version alone (1.22.3) is shared by stock, the fork's
# Beryl builds and OpenSSL rebuilds. Include the resolved executable path, the
# full --version output (LLVM line included) and the compiler's own exec and
# library paths, so swapping compilers cannot reuse another build's cache or
# silently keep its binaries as up to date.
CRYSTAL_BIN=$(command -v crystal 2>/dev/null || true)
CRYSTAL_REAL_BIN="$CRYSTAL_BIN"
while [ -L "$CRYSTAL_REAL_BIN" ]; do
    link=$(readlink "$CRYSTAL_REAL_BIN") || break
    case "$link" in
        /*) CRYSTAL_REAL_BIN="$link" ;;
        *) CRYSTAL_REAL_BIN="$(dirname "$CRYSTAL_REAL_BIN")/$link" ;;
    esac
done
CRYSTAL_COMPILER_TAG=$(printf '%s\n%s\n%s\n%s\n' \
    "$CRYSTAL_REAL_BIN" \
    "$(crystal --version 2>/dev/null)" \
    "$(crystal env CRYSTAL_EXEC_PATH 2>/dev/null || true)" \
    "$(crystal env CRYSTAL_PATH 2>/dev/null || true)" \
    | cksum | awk '{print $1}')
CACHE_PARENT="${CRYSTAL_CACHE_DIR:-$CACHE_ROOT}"
FLAGS_TAG=""
if [ -n "$TLS_BACKEND_FLAG" ] || [ -n "${CRYSTAL_EXTRA_FLAGS:-}" ]; then
    FLAGS_TAG="-flags-$(printf '%s|%s' "$TLS_BACKEND_FLAG" "${CRYSTAL_EXTRA_FLAGS:-}" | cksum | awk '{print $1}')"
fi
CACHE_DIR_ROOT="$CACHE_PARENT/$BUILD_MODE${STATIC:+-static}${CRYSTAL_VERSION_TAG:+-crystal-$CRYSTAL_VERSION_TAG}$FLAGS_TAG-compiler-$CRYSTAL_COMPILER_TAG"
mkdir -p "$CACHE_DIR_ROOT"

# Compile-time build provenance, baked into every binary that requires
# src/krikri/version.cr and read back on the next run via
# `krikri-playbook --build-details` (bin/ is its own stamp; see the
# self-report comment block at the top of this script). The commit gets a
# -dirty suffix when the worktree has local changes, so a binary built
# from uncommitted edits says so.
KRIKRI_BUILD_COMMIT=""
if git rev-parse --git-dir >/dev/null 2>&1; then
    KRIKRI_BUILD_COMMIT=$(git rev-parse HEAD 2>/dev/null || true)
    if [ -n "$KRIKRI_BUILD_COMMIT" ] && [ -n "$(git status --porcelain 2>/dev/null)" ]; then
        KRIKRI_BUILD_COMMIT="$KRIKRI_BUILD_COMMIT-dirty"
    fi
fi
export KRIKRI_BUILD_COMMIT
export KRIKRI_BUILD_COMPILER_TAG="$CRYSTAL_COMPILER_TAG"
export KRIKRI_BUILD_EXTRA_FLAGS="${CRYSTAL_EXTRA_FLAGS:-}"

# Shared scratch dir for the whole run: per-build failure output is
# recorded here (one file per build) for the parent to report once the
# pool drains. The compiler caches themselves live in $CACHE_DIR_ROOT
# above, NOT here - they must survive the run.
STATUS_DIR=$(mktemp -d)
trap 'rm -rf "$STATUS_DIR"' EXIT

# strip_release_binary: in release mode, runs 'strip --strip-unneeded'
# on the given path (a Crystal-built binary) to drop the static
# .symtab / .strtab on top of any remaining debug symbols that
# --no-debug at compile time didn't already take out. In debug mode,
# no-op (debug builds need those symbols for backtraces, and stripping
# here would silently break the minitest suite's crash forensics). Silently no-ops if 'strip' isn't on PATH - the
# build still completes, just without the size win. Hardlinks (e.g.
# each bin/plugins/<name> name pointing at bin/plugins/.fat-plugin)
# share one inode, so stripping the one path propagates to all names
# without any extra work.
STRIP_AVAILABLE=false
if command -v strip &> /dev/null; then
    STRIP_AVAILABLE=true
fi

strip_release_binary() {
    local binary="$1"
    # Only strip release builds - debug builds need the symbols.
    [ "$BUILD_MODE" = "release" ] || return 0
    # If strip isn't installed, skip silently rather than failing the
    # build - the --no-debug flag at compile time already got us most
    # of the size win.
    [ "$STRIP_AVAILABLE" = true ] || return 0
    # File might not exist (build just failed upstream); guard.
    [ -f "$binary" ] || return 0

    local before after
    before=$(stat $STAT_SIZE_FLAG "$binary" 2>/dev/null || echo 0)
    # --strip-unneeded (not just --strip-debug): drops the static
    # symbol table and string table on top of any remaining debug
    # info. --no-debug at compile time already removed the multi-MB
    # DWARF sections, so the savings from --strip-debug alone are
    # trivial (~1KB per binary, just the few leftover debug-only
    # symbols); --strip-unneeded additionally drops the static
    # .symtab / .strtab, which is the bulk of what's still in the
    # file post-link (e.g. ~450KB on bin/krikri-playbook, ~120KB on
    # the fat plugin binary, ~120KB on each standalone plugin).
    # The dynamic symbol table (.dynsym) is preserved - that's what
    # the runtime linker needs, and what Crystal's own exception
    # handling uses for backtraces (function names will show as `??`
    # in a crash dump since the static table is gone, but the crash
    # itself will still be reported with line numbers / addresses,
    # not a missing-binary total failure).
    strip $STRIP_FLAGS "$binary" 2>/dev/null
    after=$(stat $STAT_SIZE_FLAG "$binary" 2>/dev/null || echo 0)
    if [ "$before" -gt 0 ] && [ "$after" -gt 0 ] && [ "$after" -lt "$before" ]; then
        local saved=$((before - after))
        # Use a unit that fits the size: a few hundred KB of .symtab
        # would round to "0.0M" with one decimal, which is misleading
        # when --no-debug already grabbed the lion's share. 1024-byte
        # threshold for "M", else "K" (or "B" for the very tiny).
        local saved_str
        if [ "$saved" -ge 1048576 ]; then
            saved_str=$(awk "BEGIN { printf \"%.1fM\", $saved / 1048576 }")
        elif [ "$saved" -ge 1024 ]; then
            saved_str=$(awk "BEGIN { printf \"%.0fK\", $saved / 1024 }")
        else
            saved_str="${saved}B"
        fi
        echo -e "   ${BLUE}↳${NC} stripped $binary (saved ${saved_str})"
    fi
}

# launch_bg: run "$@" (a build function) in the background while
# keeping at most $PARALLEL_JOBS builds in flight. Polls the running
# job count instead of using `wait -n`, which macOS's bash 3.2 lacks.
launch_bg() {
    # Every crystal compile goes through here. Taking the compile lock before the
    # backgrounding keeps it in the main shell, so COMPILE_LOCK_TAKEN persists.
    take_compile_lock
    while [ "$(jobs -rp | wc -l)" -ge "$PARALLEL_JOBS" ]; do
        sleep 0.1
    done
    "$@" &
}

# build_main_exec: compile one main executable. Runs in a background
# subshell (via launch_bg), so it cannot exit the parent on failure -
# it records the compiler output in $STATUS_DIR instead and the parent
# reports it in the original per-binary format after the pool drains.
# Its own CRYSTAL_CACHE_DIR keeps it from racing the other concurrent
# builds (same isolation the parallel plugin builds already use).
# The ✓/✗ line is printed as one whole line from here (not the old
# echo -n prefix + result suffix) because the prefix lines of
# concurrently-starting builds would otherwise overwrite each other.
build_main_exec() {
    local name="$1" source="$2" binary="$3"
    if OUTPUT=$(CRYSTAL_CACHE_DIR="$CACHE_DIR_ROOT/cache-$name" crystal build "$source" -o "$binary" $BUILD_FLAGS 2>&1); then
        strip_release_binary "$binary"
        echo -e "   Building $name... ${GREEN}✓${NC}"
    else
        echo -e "   Building $name... ${RED}✗${NC}"
        printf '%s\n' "$OUTPUT" > "$STATUS_DIR/main-$name.fail"
        rm -rf "$CACHE_DIR_ROOT/cache-$name"
    fi
}

# Build main executable
# The three main executables are mutually independent (none of them
# consumes another's output), so their builds run concurrently with
# each other AND with the fat plugin binary further down. Staleness
# stays serial here - the checks are cheap mtime/find scans; only the
# `crystal build` work goes to the parallel pool (launched at the
# build_fat_plugin call site, after that function is defined).
MAIN_BUILDS=()

# The mtime staleness checks below only ever compare source vs binary
# timestamps, so switching BUILD_MODE (debug <-> --release) with no
# source edits looked "up to date" and silently kept serving the OLD
# flavor's binary - `./build.sh --release` right after a debug build
# was a no-op that still printed success. Each binary's own `--version`
# (via Krikri.version_info's `Build: release|debug` line) is the one
# ground truth for what it was actually compiled as, so check it
# directly instead of trying to infer it from mtimes.
MAIN_BINARY="$OUTPUT_DIR/krikri-playbook"
MAIN_SOURCE="krikri-playbook.cr"

# Self-report/linkage staleness (replaces the deprecated .build-stamp
# file): the mtime checks below only answer "is this binary older than
# its sources", and the per-binary --version check only covers the
# debug/release mode - neither notices that bin/ was last LINKED or
# FLAGGED differently from what this run asks for. Found live: bin/
# held dynamic glibc-2.41 binaries, `./build.sh --release --static` in
# an Alpine container reported success while rebuilding nothing, and
# those dynamic binaries were then uploaded to Ubuntu 22.04 hosts where
# they failed with "GLIBC_2.38 not found". The main binary's own
# `--build-details` (its compile-time provenance: flavor, requested
# linkage, TLS backend, compiler identity, extra flags) is compared
# against what this run asks for; any mismatch (or file(1) disagreeing
# about the main binary's actual linkage) rebuilds EVERYTHING - one
# binary from another build means they all are. --force skips the
# checks entirely.
FORCE_ALL=false
REBUILD_REASON=""
if [ "$FORCE" = true ]; then
    FORCE_ALL=true
    REBUILD_REASON="--force requested"
else
    details=$(binary_build_details "$MAIN_BINARY")
    linkage=$(binary_linkage "$MAIN_BINARY")
    requested_tls="default"
    case "$TLS_BACKEND_FLAG" in
        -Duse_beryl)   requested_tls="beryl" ;;
        -Duse_openssl) requested_tls="openssl" ;;
    esac
    if [ -z "$details" ]; then
        # Binary predates --build-details (or bin/ is empty): fall back to
        # what it can still tell us - the --version flavor line and
        # file(1) linkage - the same trust level the old no-stamp
        # backfill path had. A mode mismatch is left to the per-binary
        # --version checks below.
        if [ -n "$linkage" ] && [ "$linkage" != "$WANT_STATIC_LINKAGE" ]; then
            FORCE_ALL=true
            REBUILD_REASON="binaries are ${linkage}-linked but $STATIC_WORD was requested"
        fi
    elif [ "$(detail_field flavor "$details")" != "$BUILD_MODE" ]; then
        FORCE_ALL=true
        REBUILD_REASON="bin/ was built as '$(detail_field flavor "$details")', '$BUILD_MODE' requested"
    elif [ "$(detail_field linkage "$details")" != "$STATIC_WORD" ]; then
        FORCE_ALL=true
        REBUILD_REASON="bin/ was built $(detail_field linkage "$details")-linked, $STATIC_WORD was requested"
    elif [ "$(detail_field tls "$details")" != "$requested_tls" ]; then
        FORCE_ALL=true
        REBUILD_REASON="bin/ was built with TLS '$(detail_field tls "$details")', '$requested_tls' requested"
    elif [ "$(detail_field compiler_tag "$details")" != "$CRYSTAL_COMPILER_TAG" ]; then
        FORCE_ALL=true
        REBUILD_REASON="bin/ was built with compiler '$(detail_field compiler_tag "$details")', current compiler is '$CRYSTAL_COMPILER_TAG' ($CRYSTAL_VERSION_TAG)"
    elif [ "$(detail_field extra_flags "$details")" != "${CRYSTAL_EXTRA_FLAGS:-}" ]; then
        FORCE_ALL=true
        REBUILD_REASON="bin/ was built with CRYSTAL_EXTRA_FLAGS='$(detail_field extra_flags "$details")', '${CRYSTAL_EXTRA_FLAGS:-}' requested"
    elif [ -n "$linkage" ] && [ "$linkage" != "$WANT_STATIC_LINKAGE" ]; then
        FORCE_ALL=true
        REBUILD_REASON="binaries are ${linkage}-linked but $STATIC_WORD was requested"
    fi
fi
if [ "$FORCE_ALL" = true ]; then
    echo -e "${YELLOW}♻  Rebuilding everything: $REBUILD_REASON${NC}"
    echo ""
fi

echo -e "${YELLOW}🔨 Building main executable...${NC}"

# Check if main executable needs rebuilding
NEEDS_BUILD=false

if [ "$FORCE_ALL" = true ]; then
    NEEDS_BUILD=true
elif [ ! -f "$MAIN_BINARY" ]; then
    NEEDS_BUILD=true
elif [ "$MAIN_SOURCE" -nt "$MAIN_BINARY" ]; then
    NEEDS_BUILD=true
elif find src -name '*.cr' -newer "$MAIN_BINARY" -print -quit | grep -q .; then
    # krikri-playbook.cr's own mtime doesn't change when only its src/ deps do
    NEEDS_BUILD=true
elif [ -d lib ] && find lib -name '*.cr' -newer "$MAIN_BINARY" -print -quit | grep -q .; then
    # A `shards update` (e.g. pulling in a the Jinja engine fork fix) touches
    # lib/'s own mtimes but never krikri-playbook.cr's - without this
    # check the whole rebuild silently no-ops, compiling nothing, and
    # every subsequent "verify the fix" step re-tests the SAME stale
    # binary. Found live: round 116's wordwrap fix appeared to not
    # apply at all across two separate `./build.sh` runs, each
    # reporting success, until this was added.
    NEEDS_BUILD=true
elif find data -newer "$MAIN_BINARY" -print -quit | grep -q .; then
    # data/argspecs.json is compile-time embedded by
    # src/krikri/argspec_validator.cr's read_file, so an edit there
    # changes behavior without touching a single .cr file - and the
    # same "up to date", stale-binary no-op above then hides it
    # (found live while restoring a dropped module's spec entry,
    # issue #2641).
    NEEDS_BUILD=true
elif [ -n "$(binary_build_flavor "$MAIN_BINARY")" ] && [ "$(binary_build_flavor "$MAIN_BINARY")" != "$BUILD_MODE" ]; then
    NEEDS_BUILD=true
fi

if [ "$NEEDS_BUILD" = true ]; then
    MAIN_BUILDS+=("krikri-playbook|$MAIN_SOURCE|$MAIN_BINARY")
else
    echo -e "   ${BLUE}✓${NC} krikri-playbook (up to date)"
    echo -e "${GREEN}✅ Main executable up to date${NC}"
fi

# krikri (ad-hoc CLI) is not a separate build: bin/krikri is a hardlink
# of bin/krikri-playbook, which runs Krikri::AdhocCli when exec'd under
# that name (see krikri-playbook.cr). Building krikri.cr on its own
# compiled the whole engine a second time (~14s and ~2GB per build).
# The link is (re)made after the pool drains, below.
ADHOC_BINARY="$OUTPUT_DIR/krikri"
# krikri-vault (ansible-vault counterpart) is the same kind of link, for
# the same reason: Krikri::VaultCli runs when exec'd as krikri-vault.
VAULT_BINARY="$OUTPUT_DIR/krikri-vault"

# Build krikri-lint (static analysis, see krikri-lint.md)
echo -e "${YELLOW}🔨 Building krikri-lint...${NC}"

LINT_BINARY="$OUTPUT_DIR/krikri-lint"
LINT_SOURCE="krikri-lint.cr"

NEEDS_BUILD=false

if [ "$FORCE_ALL" = true ]; then
    NEEDS_BUILD=true
elif [ ! -f "$LINT_BINARY" ]; then
    NEEDS_BUILD=true
elif [ "$LINT_SOURCE" -nt "$LINT_BINARY" ]; then
    NEEDS_BUILD=true
elif find src -name '*.cr' -newer "$LINT_BINARY" -print -quit | grep -q .; then
    # All of src/, not just src/krikri_lint: krikri-lint.cr also requires
    # src/krikri/version.cr, unsafe_values.cr, yaml_bigint.cr,
    # stdio_pipe_guard.cr, bigint_json.cr, collection_index.cr,
    # builtin_module_names_data.cr, param_sentinels.cr,
    # python_filter_runner.cr, spawn_error.cr, controller_python.cr and
    # task_executor/output_routing.cr (12 of its 33 src files live outside
    # src/krikri_lint/), so a subtree-only scan kept serving a stale lint
    # binary - while printing "up to date" - after edits to any of them.
    # The wider scan costs ~3ms over this tree's ~300 .cr files.
    NEEDS_BUILD=true
elif [ -d lib ] && find lib -name '*.cr' -newer "$LINT_BINARY" -print -quit | grep -q .; then
    NEEDS_BUILD=true
elif find data -newer "$LINT_BINARY" -print -quit | grep -q .; then
    # src/krikri_lint/arg_specs.cr embeds data/argspecs.json the same way
    # (see the main binary's data/ check above).
    NEEDS_BUILD=true
elif [ -n "$(binary_build_flavor "$LINT_BINARY")" ] && [ "$(binary_build_flavor "$LINT_BINARY")" != "$BUILD_MODE" ]; then
    NEEDS_BUILD=true
fi

if [ "$NEEDS_BUILD" = true ]; then
    MAIN_BUILDS+=("krikri-lint|$LINT_SOURCE|$LINT_BINARY")
else
    echo -e "   ${BLUE}✓${NC} krikri-lint (up to date)"
    echo -e "${GREEN}✅ krikri-lint up to date${NC}"
fi
echo ""

# Build krikri-capture-case (divergence corpus capture tool, see
# src/krikri/divergence_transcript.cr). Nothing shipped links it, but it is
# the only sanctioned way to record a case's expected.out and it must exist as
# a prebuilt binary: test/fixtures/divergence/README.md points at it, and a
# script that compiled itself per call would be slow and would take the host
# compile lock in the middle of a round.
echo -e "${YELLOW}🔨 Building krikri-capture-case...${NC}"

CAPTURE_BINARY="$OUTPUT_DIR/krikri-capture-case"
CAPTURE_SOURCE="krikri-capture-case.cr"

NEEDS_BUILD=false

if [ "$FORCE_ALL" = true ]; then
    NEEDS_BUILD=true
elif [ ! -f "$CAPTURE_BINARY" ]; then
    NEEDS_BUILD=true
elif [ "$CAPTURE_SOURCE" -nt "$CAPTURE_BINARY" ]; then
    NEEDS_BUILD=true
elif find src -name '*.cr' -newer "$CAPTURE_BINARY" -print -quit | grep -q .; then
    # It requires src/krikri/divergence_transcript.cr, so an edit there must
    # rebuild it - the same all-of-src/ scan the other binaries use.
    NEEDS_BUILD=true
fi

if [ "$NEEDS_BUILD" = true ]; then
    MAIN_BUILDS+=("krikri-capture-case|$CAPTURE_SOURCE|$CAPTURE_BINARY")
else
    echo -e "   ${BLUE}✓${NC} krikri-capture-case (up to date)"
    echo -e "${GREEN}✅ krikri-capture-case up to date${NC}"
fi
echo ""

# Build audit_ledger (audit coverage ledger tool, scripts/audit_ledger.cr).
# Stdlib-only, so it depends on nothing in src/ and builds small beside
# krikri-capture-case. Ledger work runs from bin/audit_ledger without
# triggering a suite compile or taking the compile lock at run time.
echo -e "${YELLOW}🔨 Building audit_ledger...${NC}"

AUDIT_LEDGER_BINARY="$OUTPUT_DIR/audit_ledger"
AUDIT_LEDGER_SOURCE="scripts/audit_ledger.cr"

NEEDS_BUILD=false

if [ "$FORCE_ALL" = true ]; then
    NEEDS_BUILD=true
elif [ ! -f "$AUDIT_LEDGER_BINARY" ]; then
    NEEDS_BUILD=true
elif [ "$AUDIT_LEDGER_SOURCE" -nt "$AUDIT_LEDGER_BINARY" ]; then
    NEEDS_BUILD=true
fi

if [ "$NEEDS_BUILD" = true ]; then
    MAIN_BUILDS+=("audit_ledger|$AUDIT_LEDGER_SOURCE|$AUDIT_LEDGER_BINARY")
else
    echo -e "   ${BLUE}✓${NC} audit_ledger (up to date)"
    echo -e "${GREEN}✅ audit_ledger up to date${NC}"
fi
echo ""

# Build audit_argspec_gaps (argspec-gap ranking tool, scripts/audit_argspec_gaps.cr).
# Stdlib-only like audit_ledger, and used to seed the plugin audit phase.
echo -e "${YELLOW}🔨 Building audit_argspec_gaps...${NC}"

ARGSPEC_GAPS_BINARY="$OUTPUT_DIR/audit_argspec_gaps"
ARGSPEC_GAPS_SOURCE="scripts/audit_argspec_gaps.cr"

NEEDS_BUILD=false

if [ "$FORCE_ALL" = true ]; then
    NEEDS_BUILD=true
elif [ ! -f "$ARGSPEC_GAPS_BINARY" ]; then
    NEEDS_BUILD=true
elif [ "$ARGSPEC_GAPS_SOURCE" -nt "$ARGSPEC_GAPS_BINARY" ]; then
    NEEDS_BUILD=true
fi

if [ "$NEEDS_BUILD" = true ]; then
    MAIN_BUILDS+=("audit_argspec_gaps|$ARGSPEC_GAPS_SOURCE|$ARGSPEC_GAPS_BINARY")
else
    echo -e "   ${BLUE}✓${NC} audit_argspec_gaps (up to date)"
    echo -e "${GREEN}✅ audit_argspec_gaps up to date${NC}"
fi
echo ""

# Build krikri-ssm-pipe (the target-side pipe bridge for `synchronize:`
# over aws_ssm - see krikri-ssm-pipe.cr and the published krikri-aws-ssm-rsh
# shard it wraps). Nothing links it into the controller; the hidden
# __ssm_rsync_rsh mode uploads it to the target once per host, so it must
# exist next to krikri-playbook in bin/.
echo -e "${YELLOW}🔨 Building krikri-ssm-pipe...${NC}"

SSM_PIPE_BINARY="$OUTPUT_DIR/krikri-ssm-pipe"
SSM_PIPE_SOURCE="krikri-ssm-pipe.cr"

NEEDS_BUILD=false

if [ "$FORCE_ALL" = true ]; then
    NEEDS_BUILD=true
elif [ ! -f "$SSM_PIPE_BINARY" ]; then
    NEEDS_BUILD=true
elif [ "$SSM_PIPE_SOURCE" -nt "$SSM_PIPE_BINARY" ]; then
    NEEDS_BUILD=true
elif find src -name '*.cr' -newer "$SSM_PIPE_BINARY" -print -quit | grep -q .; then
    # It requires the krikri-aws-ssm-rsh shard, so the same all-of-src/ scan
    # the other binaries use.
    NEEDS_BUILD=true
elif [ -d lib ] && find lib -name '*.cr' -newer "$SSM_PIPE_BINARY" -print -quit | grep -q .; then
    # The bridge's own code lives in lib/krikri-aws-ssm-rsh now: a shard update
    # changes what this binary does without touching a single src/ file, so
    # the src/-only scan above would keep serving a pre-switch copy.
    NEEDS_BUILD=true
fi

if [ "$NEEDS_BUILD" = true ]; then
    MAIN_BUILDS+=("krikri-ssm-pipe|$SSM_PIPE_SOURCE|$SSM_PIPE_BINARY")
else
    echo -e "   ${BLUE}✓${NC} krikri-ssm-pipe (up to date)"
    echo -e "${GREEN}✅ krikri-ssm-pipe up to date${NC}"
fi
echo ""

# Build differential_fuzz (differential fuzzing harness, see
# src/krikri/differential_fuzz/). Opt-in: no shipped binary links it, and
# its fixed-seed slice already runs in the test suite, so a plain
# ./build.sh skips it.
if [ "$BUILD_FUZZ" = true ]; then
    echo -e "${YELLOW}🔨 Building differential_fuzz...${NC}"

    FUZZ_BINARY="$OUTPUT_DIR/differential_fuzz"
    FUZZ_SOURCE="scripts/differential_fuzz.cr"

    NEEDS_BUILD=false

    if [ "$FORCE_ALL" = true ]; then
        NEEDS_BUILD=true
    elif [ ! -f "$FUZZ_BINARY" ]; then
        NEEDS_BUILD=true
    elif [ "$FUZZ_SOURCE" -nt "$FUZZ_BINARY" ]; then
        NEEDS_BUILD=true
    elif find src -name '*.cr' -newer "$FUZZ_BINARY" -print -quit | grep -q .; then
        # All of src/, not just src/krikri/differential_fuzz: runner.cr
        # requires ../variable_substitutor, which pulls in 63 of the 65 src
        # files this binary is built from - both evaluators, filters/,
        # lookups/, krikri_jinja_filters.cr, jinja_datetime.cr and more.
        # The subtree-only scan therefore missed exactly the edits this tool
        # exists to check: after touching an evaluator, a fuzz run reported
        # "no divergence" from a binary compiled against the old one.
        NEEDS_BUILD=true
    elif [ -d lib ] && find lib -name '*.cr' -newer "$FUZZ_BINARY" -print -quit | grep -q .; then
        NEEDS_BUILD=true
    elif [ -n "$(binary_build_flavor "$FUZZ_BINARY")" ] && [ "$(binary_build_flavor "$FUZZ_BINARY")" != "$BUILD_MODE" ]; then
        NEEDS_BUILD=true
    fi

    if [ "$NEEDS_BUILD" = true ]; then
        MAIN_BUILDS+=("differential_fuzz|$FUZZ_SOURCE|$FUZZ_BINARY")
    else
        echo -e "   ${BLUE}✓${NC} differential_fuzz (up to date)"
        echo -e "${GREEN}✅ differential_fuzz up to date${NC}"
    fi
else
    echo -e "   ${BLUE}-${NC} differential_fuzz (skipped: off by default, use --differential-fuzz)"
fi
echo ""

# Build plugins
echo -e "${YELLOW}🔌 Building plugins...${NC}"
# DISCOVERED from plugins/*.cr rather than hand-maintained: the old
# 102-entry literal array silently drifted from the directory it
# described (apt_key once had no entry despite a compiled binary
# existing), and nothing failed the build when it did. Every plugin
# source in plugins/ is built - there is no "listed but absent" state
# to drift into anymore. Only STANDALONE_PLUGINS and FAT_EXTRA_MODULES
# below stay hand-listed (they describe build SHAPES, not membership);
# test/unit/available_plugins_test.cr cross-checks the third list
# (module_registry.cr's AVAILABLE_PLUGINS) against this same directory.
PLUGINS=()
for plugin_source in plugins/*.cr; do
    PLUGINS+=("$(basename "$plugin_source" .cr)")
done

# These 5 stay real, independent binaries instead of joining the fat
# binary below (`facts` used to be a 6th - see FAT_EXTRA_MODULES below
# for why it no longer is):
#   - debug/assert/fail/set_fact/pause: controller-side action plugins
#     as of 0.9.482 (see action_plugin_manager.cr) - normal task
#     execution never dispatches these as a module at all anymore, so
#     they'd only ever be pulled in for `async:`/manual invocation.
#     Kept as their own binaries rather than folded in, so the fat
#     binary doesn't have to link the whole templating engine (these 2
#     - debug/assert - were the largest binaries in the tree) for a
#     path that's no longer the normal one.
STANDALONE_PLUGINS=("debug" "assert" "fail" "set_fact" "pause")

# Plugins that belong IN the fat binary but whose source does not fit
# the generator's uniform "`class XPlugin < BasePlugin` + `input =
# STDIN.gets_to_end` trailer" shape, so they are linked through a
# hand-written require + dispatch case instead of the generic loop.
#
# `facts` is the only one (OPUS_PERFORMANCE_IMPROVEMENTS.md item 2). It
# was excluded from the fat binary AND therefore from the persistent
# daemon purely because of that shape, which meant the one task that
# runs on every host in every play - frequently the slowest single step
# of a warm run - paid a fresh ssh fork and remote process spawn every
# time. Its gathering body now lives in
# `src/krikri/plugin_helpers/facts_gatherer.cr`
# (`Krikri::FactsGatherer.run`), which both this binary and the
# still-buildable standalone `plugins/facts.cr` driver call, so there is
# exactly one implementation and its output is unchanged.
FAT_EXTRA_MODULES=("facts")

# Every other plugin: one binary (see build_fat_plugin below) instead of
# 81 separate ones. All 81 share the exact same shape - one
# `class XPlugin < BasePlugin` + a 4-line `STDIN.gets_to_end` driver
# trailer (verified: `grep -c 'plugin.run' plugins/*.cr` is 1 for every
# non-facts file) - so each one re-linking its own private copy of the
# Crystal runtime + json + base_plugin was pure waste. 372 MB -> ~15 MB
# measured on this tree at 0.9.480, before debug/assert (the 2 largest,
# ~27 MB combined) were pulled into STANDALONE_PLUGINS above.
FAT_PLUGINS=()
for plugin in "${PLUGINS[@]}"; do
    is_standalone=false
    for standalone in "${STANDALONE_PLUGINS[@]}"; do
        [ "$plugin" = "$standalone" ] && is_standalone=true && break
    done
    [ "$is_standalone" = false ] && FAT_PLUGINS+=("$plugin")
done

# FAT_PLUGINS drives hardlinking and staleness checks as well as source
# inclusion, so the extra modules join it here; the generator below
# skips them in its source-inclusion and dispatch loops and emits their
# hand-written equivalents instead.
FAT_PLUGINS+=("${FAT_EXTRA_MODULES[@]}")

# Orphan prune: `bin/` is not version-controlled and nothing ever resets it,
# so a module DELETED from plugins/ leaves its old binary behind forever.
# test/unit/plugin_shared_libraries_test.cr reads every real binary in
# bin/plugins, so a leftover from an older checkout fails it for a module no
# source builds any more (the twelve narrowly-scoped ports removed in 0.9.3135
# left stale rabbitmq_user/rabbitmq_plugin/zypper/... binaries, and
# rabbitmq_user's older build links libxml2). Nothing uploads an orphan -
# plugin_manager resolves names from the current plugin set - so pruning is
# what an up-to-date bin/plugins would already look like. Dotfiles
# (.fat-plugin) are the build's own, never a plugin name.
for existing in "$PLUGINS_DIR"/*; do
    [ -f "$existing" ] || continue
    existing_name=$(basename "$existing")
    case "$existing_name" in
        .*) continue ;;
    esac
    keep=false
    for plugin in "${STANDALONE_PLUGINS[@]}" "${FAT_PLUGINS[@]}"; do
        if [ "$existing_name" = "$plugin" ]; then
            keep=true
            break
        fi
    done
    if [ "$keep" = false ]; then
        rm -f "$existing"
        echo -e "   ${YELLOW}pruned stale plugin binary${NC} $existing_name (no plugins/$existing_name.cr)"
    fi
done

# Builds (only when actually stale) ONE binary covering every plugin in
# FAT_PLUGINS, dispatched at runtime by argv[0]'s basename (the same
# trick busybox uses for its own multi-call binary) - see the generated
# file's own trailer for the exact dispatch. Then hardlinks
# $PLUGINS_DIR/<name> for every FAT_PLUGINS name onto that one binary,
# so get_local_plugin_path/upload_plugins_to_host/remote_plugin_target
# in plugin_manager.cr need ZERO changes: each name still resolves to a
# real, independently-named, directly-executable file at exactly the
# path they already expect - it just happens to share one inode with 80
# others instead of being 80 separate copies of the runtime. Verified
# with a real hardlinked build: `du` on the directory reports the
# shared-inode size once, not once per name, and each hardlinked name
# dispatches correctly via `File.basename(PROGRAM_NAME)`.
# fat_plugin_needs_build: status 0 when the fat plugin binary must be rebuilt.
# Split out of build_fat_plugin so the launch site can decide, in the main
# shell, whether to launch a compile at all (launch_bg takes the compile lock,
# and an up-to-date fat plugin must not wait for it).
fat_plugin_needs_build() {
    local fat_binary="$PLUGINS_DIR/.fat-plugin"
    if [ "$FORCE_ALL" = true ]; then
        return 0
    elif [ ! -f "$fat_binary" ]; then
        return 0
    fi
    for plugin in "${FAT_PLUGINS[@]}"; do
        if [ "plugins/$plugin.cr" -nt "$fat_binary" ]; then
            return 0
        fi
    done
    if find src -name '*.cr' -newer "$fat_binary" -print -quit | grep -q .; then
        return 0
    fi
    if [ -d lib ] && find lib -name '*.cr' -newer "$fat_binary" -print -quit | grep -q .; then
        return 0
    fi
    return 1
}

build_fat_plugin() {
    local fat_binary="$PLUGINS_DIR/.fat-plugin"
    local generated="plugins/.fat_plugin_generated.cr"

    local needs_build=false
    fat_plugin_needs_build && needs_build=true

    if [ "$needs_build" = true ]; then
        echo -e "   ${YELLOW}Building fat plugin binary (${#FAT_PLUGINS[@]} modules)...${NC}"

        {
            echo 'require "json"'
            echo 'require "../src/krikri/plugin_daemon"'
            echo 'require "../src/krikri/plugin_stdio"'
            echo 'require "../src/krikri/plugin_helpers/facts_gatherer"'
            for plugin in "${FAT_PLUGINS[@]}"; do
                is_extra=false
                for extra in "${FAT_EXTRA_MODULES[@]}"; do
                    [ "$plugin" = "$extra" ] && is_extra=true && break
                done
                # Extras have no BasePlugin-shaped source to splice in -
                # their implementation is required above and dispatched
                # by hand below.
                [ "$is_extra" = true ] && continue
                # Requires stay relative to plugins/ (unchanged) since
                # the generated file lives there too. Strips the
                # shebang line and everything from the shared 4-line
                # driver trailer onward (`input = STDIN.gets_to_end` -
                # a plain grep for the exact line every plugin's
                # trailer starts with, see this array's own comment
                # above for why that's safe to assume uniformly).
                sed -e '/^#!\/usr\/bin\/env crystal/d' \
                    -e '/^input = STDIN.gets_to_end/,$d' \
                    "plugins/$plugin.cr"
            done
            echo ''
            echo '# Dispatch table shared by both entry paths below - the one-shot'
            echo '# path (argv[0]-basename-selected, busybox-style multi-call binary)'
            echo '# and the persistent --daemon path (SUGGESTED_PERFORMANCE_'
            echo '# IMPROVEMENTS.md item #15, plugin_daemon.cr) - a daemon request'
            echo '# carries its own module name in the wire protocol instead of'
            echo '# relying on argv[0], since one daemon process serves every module'
            echo '# a host needs, not just the one name it happened to be exec'"'"'d as.'
            echo '# #run_and_capture (not #run) so this returns the JSON String'
            echo '# instead of printing it - required for the daemon path, which'
            echo '# frames and writes the response itself; harmless for the one-shot'
            echo '# path below, which just puts() the returned string same as before.'
            echo '# Returns nil (not a JSON error) for an unrecognized name -'
            echo '# deliberately, so each entry path below can keep its own prior'
            echo '# "unknown module" behavior rather than this refactor silently'
            echo '# changing either one: the one-shot path'"'"'s STDERR+exit(1) (matches'
            echo '# every hardlinked name always being a real FAT_PLUGINS entry, so'
            echo '# this has always been unreachable in practice, not something worth'
            echo '# changing as a side effect of an unrelated refactor) versus the'
            echo '# daemon path, which must never exit the whole long-lived process'
            echo '# over one bad request - it turns a nil into a normal JSON failed'
            echo '# result instead, so an unknown module fails just that ONE task.'
            echo 'module Krikri::FatPluginDispatch'
            echo '  def self.call(name : String, config : JSON::Any) : String?'
            echo '    case name'
            for plugin in "${FAT_PLUGINS[@]}"; do
                is_extra=false
                for extra in "${FAT_EXTRA_MODULES[@]}"; do
                    [ "$plugin" = "$extra" ] && is_extra=true && break
                done
                [ "$is_extra" = true ] && continue
                # sed, not grep -oP: -P (PCRE, needed for \K/lookahead) is a
                # GNU-grep-only extension - BSD grep (macOS) rejects it
                # outright. This basic-regex capture-group form works
                # identically on GNU and BSD sed. The superclass is not
                # spelled out any more, so a plugin may extend a shared
                # base: docker_compose_v2 and docker_compose_v2_pull both
                # subclass PluginHelpers::ComposeV2BasePlugin, itself the
                # BasePlugin subclass. One class declaration per plugin
                # file is the existing convention (head -1 keeps it that
                # way).
                cls=$(sed -n 's/^[[:space:]]*class \([A-Za-z_][A-Za-z0-9_]*Plugin\) < .*/\1/p' "plugins/$plugin.cr" | head -1)
                echo "    when \"$plugin\""
                echo "      Krikri::$cls.new(config).run_and_capture"
            done
            # FAT_EXTRA_MODULES: hand-written, since these have no
            # BasePlugin class for the loop above to name. FactsGatherer
            # .run returns the same JSON string run_and_capture does.
            echo '    when "facts"'
            echo '      Krikri::FactsGatherer.run(config)'
            echo '    else'
            echo '      nil'
            echo '    end'
            echo '  end'
            echo 'end'
            echo ''
            echo '# Wire this binary'"'"'s dispatch table into the src-side indirection the'
            echo '# gather_facts multi-module dispatch (FACTS_MODULES) calls through: the'
            echo '# facts gatherer lives in src/ (also compiled into krikri-playbook, which'
            echo '# has no plugin table), so it can only dispatch a listed fact module'
            echo '# in-process via this registration (in_process_module_dispatch.cr).'
            echo 'Krikri::InProcessModuleDispatch.handler = ->(name : String, config : JSON::Any) { Krikri::FatPluginDispatch.call(name, config) }'
            echo ''
            echo '# argv[0]'"'"'s basename picks the module for the one-shot path (the OS'
            echo '# sets PROGRAM_NAME to whichever hardlinked path was actually exec'"'"'d,'
            echo '# local or remote, batched or not - build_fat_plugin'"'"'s own comment in'
            echo '# build.sh has the full rationale); `--daemon` is a distinct,'
            echo '# additional invocation shape of this SAME binary (started via its'
            echo '# real `.fat-plugin` path, not a per-module hardlink, so PROGRAM_NAME'
            echo '# is irrelevant to it), not a new file to upload/dedupe.'
            echo 'Krikri::PluginStdio.configure_log'
            echo 'if ARGV[0]? == "--daemon"'
            echo '  Krikri::PluginDaemon.serve do |name, config|'
            echo '    Krikri::FatPluginDispatch.call(name, config) ||'
            echo '      {"changed" => false, "failed" => true, "msg" => "unknown plugin: #{name}"}.to_json'
            echo '  end'
            echo 'else'
            echo '  name = File.basename(PROGRAM_NAME)'
            echo '  config = JSON.parse(STDIN.gets_to_end)'
            echo '  if result = Krikri::PluginStdio.with_stdout_on_stderr { Krikri::FatPluginDispatch.call(name, config) }'
            echo '    puts result'
            echo '  else'
            echo '    STDERR.puts "unknown plugin: #{name}"'
            echo '    exit 1'
            echo '  end'
            echo 'end'
        } > "$generated"

        # archive/mysql_db/postgresql_db (part of FAT_PLUGINS) need the
        # same static-bz2 link fix their own individual builds used to
        # apply separately (see the libbz2 comment further below,
        # still used for the STANDALONE_PLUGINS loop) - applying it to
        # the whole fat binary is harmless for the other 78 modules and
        # keeps the same missing-libbz2.so.1.0-on-RHEL fix intact.
        # Skipped under --static: a fully static build already links
        # bz2 (and everything else) statically with no runtime .so
        # dependency at all, so the manual partial-static trick is both
        # redundant and actively conflicts with the compiler's own
        # global --static flag (confirmed live: "attempted static link
        # of dynamic object" on libbz2.so/libssl.so/etc - the combined
        # -Wl,-Bstatic ... -Wl,-Bdynamic ... --static sequence leaves
        # ld in a contradictory mode for every library after bz2).
        # Also skipped on Darwin: -Wl,-Bstatic/-Bdynamic are GNU-ld
        # syntax that Apple's linker (invoked via clang here) doesn't
        # understand, and the libbz2.so.1.0-missing-on-RHEL problem this
        # trick works around doesn't exist on macOS at all (no bare-RHEL
        # equivalent target, and Homebrew's libbz2 is always present at
        # its fixed dylib path).
        fat_link_flags=()
        if [ "$STATIC" != true ] && [ "$IS_DARWIN" != true ]; then
            fat_link_flags=("--link-flags=-Wl,-Bstatic -lbz2 -Wl,-Bdynamic")
        fi
        if OUTPUT=$(CRYSTAL_CACHE_DIR="$CACHE_DIR_ROOT/cache-fat-plugin" crystal build "$generated" -o "$fat_binary" $BUILD_FLAGS "${fat_link_flags[@]}" 2>&1); then
            chmod +x "$fat_binary"
            strip_release_binary "$fat_binary"
            echo -e "   ${GREEN}✓${NC} fat plugin binary"
        else
            echo -e "   ${RED}✗${NC} fat plugin binary"
            # Can't exit from here: this builder now runs in a
            # background subshell alongside the main executables, and
            # a subshell exit wouldn't stop the parent. Record the
            # compiler output for the parent to report and bail on,
            # in the same format the serial build used.
            printf '%s\n' "$OUTPUT" > "$STATUS_DIR/FAT_BUILD.fail"
            rm -rf "$CACHE_DIR_ROOT/cache-fat-plugin"
            return 1
        fi
    else
        echo -e "   ${BLUE}✓${NC} fat plugin binary (up to date)"
    fi

    # Cheap regardless of whether a rebuild just happened - relink any
    # name that's missing or (rare: a previous non-fat build left a real
    # standalone file at this path) not already hardlinked to the
    # current fat binary.
    local fat_inode
    fat_inode=$(stat $STAT_INODE_FLAG "$fat_binary")
    for plugin in "${FAT_PLUGINS[@]}"; do
        local target="$PLUGINS_DIR/$plugin"
        if [ ! -e "$target" ] || [ "$(stat $STAT_INODE_FLAG "$target" 2>/dev/null)" != "$fat_inode" ]; then
            ln -f "$fat_binary" "$target"
        fi
    done
}

# Action-plugin staleness scan (cheap mtime checks, no compilation).
# The 5 STANDALONE_PLUGINS are ONE busybox-style multi-call binary,
# $PLUGINS_DIR/.action-plugin, hardlinked under each name and dispatched
# by argv[0] exactly like the fat plugin. They used to be 5 separate
# builds that each compiled the templating engine on its own (~26s of
# compiler time after any src/ edit, 1.3GB peak each for debug/assert);
# one build of the union costs about as much as debug alone. Still kept
# apart from the fat binary so the fat binary does not link the
# templating engine (see STANDALONE_PLUGINS above). Not daemon-capable:
# plugin_manager only treats the .fat-plugin inode as such.
ACTION_BINARY="$PLUGINS_DIR/.action-plugin"
PLUGIN_COUNT=${#STANDALONE_PLUGINS[@]}
TO_BUILD=()
ACTION_NEEDS_BUILD=false
if [ "$FORCE_ALL" = true ] || [ ! -f "$ACTION_BINARY" ]; then
    ACTION_NEEDS_BUILD=true
else
    for plugin in "${STANDALONE_PLUGINS[@]}"; do
        if [ "plugins/$plugin.cr" -nt "$ACTION_BINARY" ]; then
            ACTION_NEEDS_BUILD=true
            break
        fi
    done
    # A src/ or lib/ dependency changing leaves every plugin source's
    # own mtime alone - same gap the main executable's check covers.
    if [ "$ACTION_NEEDS_BUILD" = false ] && find src -name '*.cr' -newer "$ACTION_BINARY" -print -quit | grep -q .; then
        ACTION_NEEDS_BUILD=true
    fi
    if [ "$ACTION_NEEDS_BUILD" = false ] && [ -d lib ] && find lib -name '*.cr' -newer "$ACTION_BINARY" -print -quit | grep -q .; then
        ACTION_NEEDS_BUILD=true
    fi
fi
if [ "$ACTION_NEEDS_BUILD" = true ]; then
    TO_BUILD=("${STANDALONE_PLUGINS[@]}")
else
    echo -e "   ${BLUE}✓${NC} action plugin binary (up to date)"
fi

REBUILT_COUNT=${#TO_BUILD[@]}

# archive/mysql_db/postgresql_db all use the bz2 shard's real
# libbz2 C binding (Compress::BZ2::Writer/Reader), which links
# -lbz2 dynamically by default. libbz2.so.1.0 ships in Ubuntu's
# base image but NOT in a base/minimal RHEL-family (Rocky/CentOS/
# Alma) one - found live benchmarking a Rocky 9.6 target (0.9.474):
# all three crashed at plugin-execution time with "error while
# loading shared libraries: libbz2.so.1.0: cannot open shared
# object file", even for a task never touching a .bz2 path at all
# (a shared-library load failure happens at process start, before
# main() ever runs). `-Wl,-Bstatic -lbz2 -Wl,-Bdynamic` statically
# links just libbz2 (confirmed via `ldd` - no libbz2.so entry
# remains) while leaving every other dynamic dependency (openssl,
# pcre2, glibc itself) untouched, matching this codebase's existing
# "glibc is a non-issue, no full static/musl build needed" stance -
# this fixes the one specific library that WAS missing rather than
# switching the whole build to static linking.
# (Every one of these is in FAT_PLUGINS now; the fat build applies the fix.)


# build_action_plugin: compile the STANDALONE_PLUGINS multi-call binary
# (see ACTION_BINARY above). Each plugin source is spliced in minus its
# shebang and its `input = STDIN.gets_to_end` driver trailer (the same
# sed the fat plugin uses); the trailer itself becomes that plugin's
# entry def, so whatever a trailer does before `plugin.run` (debug and
# assert hydrate the unsafe registry first) is kept verbatim.
build_action_plugin() {
    local generated="plugins/.action_plugin_generated.cr"
    {
        echo '# Generated by build.sh (build_action_plugin) - do not edit.'
        echo 'require "../src/krikri/plugin_stdio"'
        for plugin in "${STANDALONE_PLUGINS[@]}"; do
            sed -e '/^#!\/usr\/bin\/env crystal/d' \
                -e '/^input = STDIN.gets_to_end/,$d' \
                "plugins/$plugin.cr"
        done
        for plugin in "${STANDALONE_PLUGINS[@]}"; do
            echo ''
            echo "def __krikri_action_plugin_$plugin : Nil"
            sed -n '/^input = STDIN.gets_to_end/,$p' "plugins/$plugin.cr" | sed 's/^/  /'
            echo 'end'
        done
        echo ''
        echo 'Krikri::PluginStdio.configure_log'
        echo 'case File.basename(PROGRAM_NAME)'
        for plugin in "${STANDALONE_PLUGINS[@]}"; do
            echo "when \"$plugin\" then __krikri_action_plugin_$plugin"
        done
        echo 'else'
        echo '  STDERR.puts "unknown plugin: #{File.basename(PROGRAM_NAME)}"'
        echo '  exit 1'
        echo 'end'
    } > "$generated"

    if OUTPUT=$(CRYSTAL_CACHE_DIR="$CACHE_DIR_ROOT/cache-action-plugin" crystal build "$generated" -o "$ACTION_BINARY" $BUILD_FLAGS 2>&1); then
        chmod +x "$ACTION_BINARY"
        strip_release_binary "$ACTION_BINARY"
        echo -e "   ${GREEN}✓${NC} action plugin binary (${STANDALONE_PLUGINS[*]})"
    else
        echo -e "   ${RED}✗${NC} action plugin binary"
        printf '%s\n' "$OUTPUT" > "$STATUS_DIR/ACTION_BUILD.fail"
        rm -rf "$CACHE_DIR_ROOT/cache-action-plugin"
    fi
}

# Launch the parallel pool: every stale main executable, the fat plugin
# binary (its builder is the function just defined above) and every
# stale standalone plugin. All are independent `crystal build`
# invocations; the cap is enforced by launch_bg, and every build has its
# own CRYSTAL_CACHE_DIR.
echo ""
for task in "${MAIN_BUILDS[@]}"; do
    IFS='|' read -r name source binary <<< "$task"
    launch_bg build_main_exec "$name" "$source" "$binary"
done
# The fat plugin is only launched when it is stale: an up-to-date build.sh must
# never reach launch_bg (which takes the compile lock). The else branch runs the
# function in the main shell, where it prints "up to date" and does its cheap relink.
if fat_plugin_needs_build; then
    launch_bg build_fat_plugin
else
    build_fat_plugin
fi
if [ "$REBUILT_COUNT" -gt 0 ]; then
    launch_bg build_action_plugin
fi
wait

# Report per-binary results in the original serial-build format:
# mains first, in their original order, then the fat binary - exiting
# on the first failure exactly as the serial build did (later failures
# were simply never reached before; their compiler output is captured
# in $STATUS_DIR if it becomes relevant).
for task in "${MAIN_BUILDS[@]}"; do
    IFS='|' read -r name source binary <<< "$task"
    if [ -f "$STATUS_DIR/main-$name.fail" ]; then
        echo ""
        if [ "$name" = "krikri-playbook" ]; then
            echo -e "${RED}❌ Build failed for main executable${NC}"
        else
            echo -e "${RED}❌ Build failed for $name${NC}"
        fi
        echo ""
        cat "$STATUS_DIR/main-$name.fail"
        echo ""
        exit 1
    fi
    case "$name" in
        krikri-playbook) echo -e "${GREEN}✅ Main executable built: $OUTPUT_DIR/krikri-playbook${NC}" ;;
        krikri)          echo -e "${GREEN}✅ krikri built: $OUTPUT_DIR/krikri${NC}" ;;
        krikri-lint)     echo -e "${GREEN}✅ krikri-lint built: $OUTPUT_DIR/krikri-lint${NC}" ;;
        krikri-capture-case) echo -e "${GREEN}✅ krikri-capture-case built: $OUTPUT_DIR/krikri-capture-case${NC}" ;;
        krikri-ssm-pipe) echo -e "${GREEN}✅ krikri-ssm-pipe built: $OUTPUT_DIR/krikri-ssm-pipe${NC}" ;;
        audit_ledger) echo -e "${GREEN}✅ audit_ledger built: $OUTPUT_DIR/audit_ledger${NC}" ;;
        audit_argspec_gaps) echo -e "${GREEN}✅ audit_argspec_gaps built: $OUTPUT_DIR/audit_argspec_gaps${NC}" ;;
    esac
done

# bin/krikri -> bin/krikri-playbook (multi-call, see ADHOC_BINARY above).
# Also replaces a real bin/krikri left by a pre-multi-call build.
# bin/krikri-vault gets the same link (see VAULT_BINARY). This runs on every
# build, including the no-op one where the main binary is already up to date,
# so a bin/ built before krikri-vault existed still gets it.
if [ -f "$MAIN_BINARY" ] && [ "$(stat $STAT_INODE_FLAG "$ADHOC_BINARY" 2>/dev/null)" != "$(stat $STAT_INODE_FLAG "$MAIN_BINARY")" ]; then
    ln -f "$MAIN_BINARY" "$ADHOC_BINARY"
fi
if [ -f "$MAIN_BINARY" ] && [ "$(stat $STAT_INODE_FLAG "$VAULT_BINARY" 2>/dev/null)" != "$(stat $STAT_INODE_FLAG "$MAIN_BINARY")" ]; then
    ln -f "$MAIN_BINARY" "$VAULT_BINARY"
fi

if [ -f "$STATUS_DIR/FAT_BUILD.fail" ]; then
    echo ""
    echo -e "${RED}❌ Build failed for fat plugin binary${NC}"
    echo ""
    cat "$STATUS_DIR/FAT_BUILD.fail"
    echo ""
    exit 1
fi
echo ""

if [ -f "$STATUS_DIR/ACTION_BUILD.fail" ]; then
    echo ""
    echo -e "${RED}❌ Build failed for action plugin binary (${STANDALONE_PLUGINS[*]})${NC}"
    echo ""
    cat "$STATUS_DIR/ACTION_BUILD.fail"
    echo ""
    echo -e "${YELLOW}Fix the error(s) above and run ./build.sh again${NC}"
    exit 1
fi

# Hardlink every STANDALONE_PLUGINS name onto the multi-call binary
# (also when it was up to date: a name left over as a real file from a
# pre-multi-call build must be replaced, as build_fat_plugin does).
if [ -f "$ACTION_BINARY" ]; then
    action_inode=$(stat $STAT_INODE_FLAG "$ACTION_BINARY")
    for plugin in "${STANDALONE_PLUGINS[@]}"; do
        target="$PLUGINS_DIR/$plugin"
        if [ ! -e "$target" ] || [ "$(stat $STAT_INODE_FLAG "$target" 2>/dev/null)" != "$action_inode" ]; then
            ln -f "$ACTION_BINARY" "$target"
        fi
    done
fi

echo ""
PLUGIN_COUNT=$((PLUGIN_COUNT + ${#FAT_PLUGINS[@]}))
if [ $REBUILT_COUNT -gt 0 ]; then
    echo -e "${GREEN}✅ $PLUGIN_COUNT plugins checked (${#STANDALONE_PLUGINS[@]} via action binary${REBUILT_COUNT:+, rebuilt}, ${#FAT_PLUGINS[@]} via fat binary)${NC}"
else
    echo -e "${GREEN}✅ All $PLUGIN_COUNT plugins up to date${NC}"
fi
echo ""

# The .build-stamp sidecar is deprecated - build provenance now lives in
# the binaries themselves (`krikri-playbook --build-details`, baked in
# at compile time). Remove a leftover stamp from a pre-self-report build
# so bin/ carries no stale metadata. Only reached on a fully successful
# build, like the stamp write it replaces.
rm -f "$OUTPUT_DIR/.build-stamp"

# Summary
echo -e "${BLUE}╔════════════════════════════════════════╗${NC}"
echo -e "${BLUE}║         Build Complete! 🎉             ║${NC}"
echo -e "${BLUE}╚════════════════════════════════════════╝${NC}"
echo ""
echo -e "${GREEN}Executable:${NC} $OUTPUT_DIR/krikri-playbook"
echo -e "${GREEN}Executable:${NC} $OUTPUT_DIR/krikri"
echo -e "${GREEN}Executable:${NC} $OUTPUT_DIR/krikri-vault"
echo -e "${GREEN}Plugins:${NC} $PLUGINS_DIR/ ($PLUGIN_COUNT plugins)"
echo ""
echo -e "${YELLOW}Quick Start:${NC}"
echo -e "  ${BLUE}./bin/krikri-playbook test-facts.yml${NC}"
echo -e "  ${BLUE}./bin/krikri-playbook --diff test-lineinfile.yml${NC}"
echo -e "  ${BLUE}./bin/krikri-playbook --check test-handlers.yml${NC}"
echo ""

# Show size information
if command -v du &> /dev/null; then
    TOTAL_SIZE=$(du -sh "$OUTPUT_DIR" | cut -f1)
    echo -e "${YELLOW}Build size:${NC} $TOTAL_SIZE"
fi

echo ""
echo -e "${GREEN}Happy automating! 🚀${NC}"
