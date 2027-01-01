#!/bin/bash
# krikri - Build Script
# Fast, Ansible-compatible automation tool

# Byte-wise collation for every glob/sort below: the fat binary splices
# plugins/*.cr sources in glob order, and a locale-dependent sort (macOS
# defaults to something other than C) would change the splice order and the
# generated file across runner OSes (apt_repository's include AptLockRetry
# once failed to compile exactly this way on macOS x86_64).
export LC_ALL=C

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m' # No Color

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

# binary_build_details: the binary's full build provenance as one compact
# JSON line (version, commit, flavor, linkage, TLS backend, compiler tag,
# extra flags; see Krikri.build_details_json). Empty - which callers must
# treat as "can't tell", never a mismatch on its own - when the binary is
# missing, predates the flag, or answers with OptionParser's invalid-option
# error on STDOUT; only output that starts a JSON object counts.
binary_build_details() {
    local binary="$1" out
    [ -x "$binary" ] || return 0
    out=$("$binary" --build-details 2>/dev/null || true)
    case "$out" in
        "{"*) printf '%s' "$out" | jq -e 'type == "object"' >/dev/null 2>&1 && printf '%s' "$out" ;;
    esac
}

# detail_field: one string field out of a build-details JSON line,
# parsed with jq (missing fields and empty input both yield empty).
detail_field() {
    printf '%s' "$2" | jq -r --arg f "$1" '.[$f] // empty' 2>/dev/null
}

# binary_flavor: the debug/release mode the given binary was compiled as,
# from its own self-report. The mtime checks below only answer "older
# than its sources", so switching BUILD_MODE with no source edits used to
# keep serving the old flavor's binary - the self-report is the ground
# truth. Empty (unverifiable) counts as a mismatch for the callers below.
binary_flavor() {
    detail_field flavor "$(binary_build_details "$1")"
}

# macOS ships BSD stat/strip with different flags than GNU. BSD strip has
# no --strip-unneeded equivalent (strip -S -x is closest), so Darwin
# binaries end up less aggressively stripped, but still far smaller than
# unstripped.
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
        --beryl|--openssl)
            new_flag="-Duse_${1#--}"
            if [ -n "$TLS_BACKEND_FLAG" ] && [ "$TLS_BACKEND_FLAG" != "$new_flag" ]; then
                echo -e "${RED}--beryl and --openssl are mutually exclusive${NC}"
                exit 1
            fi
            TLS_BACKEND_FLAG="$new_flag"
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
    fi    # Persistent cache dir on real disk, NOT /tmp (small tmpfs).
    STATIC_CACHE_DIR="${XDG_CACHE_HOME:-$HOME/.cache}/krikri-static"
    mkdir -p "$STATIC_CACHE_DIR"
    # The inner run is always a static release build. If bin/ currently
    # holds anything else (self-reported flavor/linkage different, or a
    # binary that does not self-report at all), the inner mtime checks
    # would wrongly call them up to date - pass --force so everything is
    # relinked statically.
    INNER_ARGS="--release --static"
    [ -n "$TLS_BACKEND_FLAG" ] && INNER_ARGS="$INNER_ARGS $TLS_BACKEND_FLAG"
    PODMAN_MAIN="$OUTPUT_DIR/krikri-playbook"
    podman_details=$(binary_build_details "$PODMAN_MAIN")
    if [ "$FORCE" = true ] \
        || [ -z "$podman_details" ] \
        || [ "$(detail_field flavor "$podman_details")" != "release" ] \
        || [ "$(detail_field linkage "$podman_details")" != "static" ]; then
        INNER_ARGS="$INNER_ARGS --force"
    fi
    PODMAN_IMAGE="docker.io/crystallang/crystal:1.22.3-alpine"
    # gmp-static is required: Alpine's gmp-dev ships no libgmp.a and the
    # link fails with 'cannot find -lgmp' without it (Crystal's Big*
    # types link libgmp).
    CONTAINER_SH="apk add --no-cache bash jq pcre2-dev pcre2-static openssl-dev openssl-libs-static zlib-static bzip2-static xz-static yaml-static gmp-dev gmp-static libevent-static && ./build.sh $INNER_ARGS"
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

# jq is needed before the --static-podman block above (it parses
# --build-details there) and by detail_field below.
if ! command -v jq &> /dev/null; then
    echo -e "${RED}❌ jq not found!${NC}"
    echo "Please install jq (used to parse --build-details JSON)."
    exit 1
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

# Refresh lib/ against shard.lock: a pulled commit that bumps a shard's
# tag changes the lock but not lib/, and building anyway compiles the new
# engine code against the OLD library (round 5466302: the lock said
# krikri-jinja v0.4.33 while lib/ still held v0.4.32, so the fix was
# silently not applied). `shards install --frozen` reinstalls only on
# that drift (a fast no-op otherwise) and never rewrites the lock, so
# unattended builders (krikri-loop's gates, krikri-role-tester's
# scheduler) never see a shard bump fail the build. The fallback matters
# for the release/CI jobs, which run `shards install --without-development`
# first: that rewrites the lock WITHOUT the development entries, and a
# full `--frozen` install then refuses ("Outdated shard.lock") - the
# retry installs production-only, which is what those jobs want anyway
# (ameba's postinstall would drop bin/ameba into the tarball).
# Worktrees symlink lib/ to the main checkout's, so installs serialize on
# this flock - not the compile lock, which a gate may already hold around
# this script. Pinned to $HOME, not XDG_CACHE_HOME (see minitest.sh: a
# launcher's XDG_CACHE_HOME splits host locks).
shards_lock="$HOME/.cache/krikri-shards.lock"
mkdir -p "$(dirname "$shards_lock")"
shards_install_locked() {
    if ! command -v flock >/dev/null 2>&1; then
        "$@"
    elif command -v timeout >/dev/null 2>&1; then
        timeout 600 flock "$shards_lock" "$@"
    else
        flock "$shards_lock" "$@"
    fi
}
if ! shards_install_locked shards install --frozen; then
    if ! shards_install_locked shards install --frozen --without-development; then
        echo -e "${RED}❌ shards install --frozen failed${NC}"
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
    # --no-debug drops the multi-MB DWARF info --release still embeds; the
    # strip step below then takes the static symtab too. Measured (0.9.497):
    # bin/ 87M -> 26M (--no-debug) -> 24M (+ strip); krikri-playbook 17M
    # -> 5.0M -> 4.4M. See strip_release_binary for the backtrace tradeoff.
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

# The linkage this run asks for, compared against each binary's
# self-reported `linkage` field.
STATIC_WORD="dynamic"
if [ "$STATIC" = true ]; then
    STATIC_WORD="static"
fi

# Parallel build cap: each release-mode compiler process peaks well over
# 1GB RSS, so the default outside EC2 (whose workers have the RAM for raw
# nproc) is min(nproc, 8). Override with BUILD_PARALLELISM=<N>.
if [ -n "$BUILD_PARALLELISM" ]; then
    PARALLEL_JOBS="$BUILD_PARALLELISM"
else
    PARALLEL_JOBS=$(nproc 2>/dev/null || echo 4)
    if ! (command -v ec2-metadata >/dev/null 2>&1 &&
          timeout 2 ec2-metadata --instance-id >/dev/null 2>&1); then
        [ "$PARALLEL_JOBS" -gt 8 ] && PARALLEL_JOBS=8
    fi
fi

# Persistent per-target compiler cache dirs, kept warm ACROSS runs (a
# release build of the main executable is ~107s cold vs ~8s warm; the old
# parallel plugin builds' mktemp-per-run caches were wiped every run).
# Keyed by build mode, static flag, flags and compiler identity so a
# different flag set or compiler can never mix cache entries, and
# per-TARGET so concurrent builds never share a dir (concurrent compilers
# in one cache dir corrupt it). Wiped by --clean and after any failed
# build, so an interrupted/corrupt cache self-heals. An ambient
# CRYSTAL_CACHE_DIR (e.g. /cache inside the --static-podman container)
# becomes the base; unset, the repo-local $CACHE_ROOT is used.
CRYSTAL_VERSION_TAG=$(crystal --version 2>/dev/null | grep -oE '[0-9]+(\.[0-9]+)+' | head -1)
# Compiler identity: the version alone (1.22.3) is shared by stock, the
# fork's Beryl builds and OpenSSL rebuilds, so the tag also covers the
# resolved executable path, the full --version output and the compiler's
# exec and library paths - swapping compilers must not reuse another
# build's cache or keep its binaries as up to date.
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

# strip_release_binary: in release mode, strip the given Crystal-built
# binary. No-op in debug (the suite's crash forensics need those symbols)
# and when strip isn't on PATH. Hardlinks share one inode, so stripping
# one path propagates to all names.
STRIP_AVAILABLE=false
if command -v strip &> /dev/null; then
    STRIP_AVAILABLE=true
fi

strip_release_binary() {
    local binary="$1"
    [ "$BUILD_MODE" = "release" ] || return 0
    [ "$STRIP_AVAILABLE" = true ] || return 0
    [ -f "$binary" ] || return 0

    local before after
    before=$(stat $STAT_SIZE_FLAG "$binary" 2>/dev/null || echo 0)
    # --strip-unneeded (not just --strip-debug): post --no-debug the
    # latter saves ~1KB, while the former also drops the static
    # .symtab/.strtab (~450KB on krikri-playbook). .dynsym stays for the
    # dynamic linker and Crystal's backtraces - function names show as
    # `??` in a crash dump, but line numbers/addresses still print.
    strip $STRIP_FLAGS "$binary" 2>/dev/null
    after=$(stat $STAT_SIZE_FLAG "$binary" 2>/dev/null || echo 0)
    if [ "$before" -gt 0 ] && [ "$after" -gt 0 ] && [ "$after" -lt "$before" ]; then
        local saved=$((before - after))
        local saved_str
        saved_str=$(awk -v s="$saved" 'BEGIN {
            if (s >= 1048576) printf "%.1fM", s / 1048576
            else if (s >= 1024) printf "%.0fK", s / 1024
            else printf "%dB", s
        }')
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
# builds.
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

# Build main executables. The mains are mutually independent, so their
# builds run concurrently with each other AND with the fat plugin binary;
# staleness stays serial here (cheap mtime/find scans), only the
# `crystal build` work goes to the parallel pool.
MAIN_BUILDS=()

MAIN_BINARY="$OUTPUT_DIR/krikri-playbook"
MAIN_SOURCE="krikri-playbook.cr"

# Self-report staleness (replaces the deprecated .build-stamp file):
# mtime checks only answer "older than its sources", so switching
# BUILD_MODE, --static or the TLS backend with no source edits used to
# look "up to date" and keep serving the old binary. Found live: bin/
# held dynamic glibc-2.41 binaries, `./build.sh --release --static` in an
# Alpine container reported success while rebuilding nothing, and those
# binaries then failed on Ubuntu 22.04 hosts with "GLIBC_2.38 not found".
# bin/krikri-playbook's own `--build-details` (flavor, linkage, TLS backend,
# compiler identity, extra flags) is compared against what this run asks
# for; any mismatch - or a binary that cannot self-report at all - rebuilds
# EVERYTHING: one binary from another build means they all are. --force
# skips the checks entirely.
FORCE_ALL=false
REBUILD_REASON=""
if [ "$FORCE" = true ]; then
    FORCE_ALL=true
    REBUILD_REASON="--force requested"
else
    details=$(binary_build_details "$MAIN_BINARY")
    requested_tls="default"
    case "$TLS_BACKEND_FLAG" in
        -Duse_beryl)   requested_tls="beryl" ;;
        -Duse_openssl) requested_tls="openssl" ;;
    esac
    if [ -z "$details" ]; then
        FORCE_ALL=true
        REBUILD_REASON="bin/krikri-playbook does not self-report its build (missing or predates --build-details)"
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
    fi
fi
if [ "$FORCE_ALL" = true ]; then
    echo -e "${YELLOW}♻  Rebuilding everything: $REBUILD_REASON${NC}"
    echo ""
fi

# needs_rebuild <binary> <source> <scan>... - the shared staleness
# policy: stale when --force was given, the binary is missing, its entry
# source is newer, or anything under a scan dir is newer. A scan is
# "<dir>:<glob>" (only that glob) or "<dir>" (every file - data/ holds
# compile-time-embedded argspecs.json, issue #2641). The whole-src/ scans
# (not just each tool's subtree) matter: these tools require src files
# from outside their subtree (krikri-lint: 12 of its 33 files; runner.cr
# requires ../variable_substitutor), and a `shards update` touches lib/'s
# mtimes but no src file (round 116's fix appeared not to apply across two
# successful builds until that check existed) - a subtree-only scan kept
# serving stale binaries while printing "up to date". Callers add their
# own self-report checks on top.
needs_rebuild() {
    local binary="$1" source="$2" scan dir glob
    [ "$FORCE_ALL" = true ] && return 0
    [ -f "$binary" ] || return 0
    [ "$source" -nt "$binary" ] && return 0
    shift 2
    for scan in "$@"; do
        dir="${scan%%:*}"
        glob="${scan#*:}"
        [ -d "$dir" ] || continue
        if [ "$glob" = "$scan" ]; then
            find "$dir" -newer "$binary" -print -quit | grep -q . && return 0
        else
            find "$dir" -name "$glob" -newer "$binary" -print -quit | grep -q . && return 0
        fi
    done
    return 1
}

# plugin_sources_newer <binary> <plugin>...: any plugins/<name>.cr newer
# than <binary>.
plugin_sources_newer() {
    local binary="$1" plugin
    shift
    for plugin in "$@"; do
        [ "plugins/$plugin.cr" -nt "$binary" ] && return 0
    done
    return 1
}

echo -e "${YELLOW}🔨 Building main executable...${NC}"

if needs_rebuild "$MAIN_BINARY" "$MAIN_SOURCE" "src:*.cr" "lib:*.cr" "data"; then
    MAIN_BUILDS+=("krikri-playbook|$MAIN_SOURCE|$MAIN_BINARY")
else
    echo -e "   ${BLUE}✓${NC} krikri-playbook (up to date)"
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

if needs_rebuild "$LINT_BINARY" "$LINT_SOURCE" "src:*.cr" "lib:*.cr" "data" \
    || [ "$(binary_flavor "$LINT_BINARY")" != "$BUILD_MODE" ]; then
    MAIN_BUILDS+=("krikri-lint|$LINT_SOURCE|$LINT_BINARY")
else
    echo -e "   ${BLUE}✓${NC} krikri-lint (up to date)"
fi
echo ""

# Build krikri-capture-case (divergence corpus capture tool, see
# src/krikri/divergence_transcript.cr - the only sanctioned way to record
# a case's expected.out, and it must exist prebuilt so a round never
# takes the host compile lock mid-flight).
echo -e "${YELLOW}🔨 Building krikri-capture-case...${NC}"

CAPTURE_BINARY="$OUTPUT_DIR/krikri-capture-case"
CAPTURE_SOURCE="krikri-capture-case.cr"

if needs_rebuild "$CAPTURE_BINARY" "$CAPTURE_SOURCE" "src:*.cr"; then
    MAIN_BUILDS+=("krikri-capture-case|$CAPTURE_SOURCE|$CAPTURE_BINARY")
else
    echo -e "   ${BLUE}✓${NC} krikri-capture-case (up to date)"
fi
echo ""

# Build audit_ledger / audit_argspec_gaps (audit tooling, scripts/).
# Stdlib-only, so no src/lib scans; bin/ use avoids a suite compile and
# the compile lock at run time.
echo -e "${YELLOW}🔨 Building audit tools...${NC}"

if needs_rebuild "$OUTPUT_DIR/audit_ledger" "scripts/audit_ledger.cr"; then
    MAIN_BUILDS+=("audit_ledger|scripts/audit_ledger.cr|$OUTPUT_DIR/audit_ledger")
else
    echo -e "   ${BLUE}✓${NC} audit_ledger (up to date)"
fi
if needs_rebuild "$OUTPUT_DIR/audit_argspec_gaps" "scripts/audit_argspec_gaps.cr"; then
    MAIN_BUILDS+=("audit_argspec_gaps|scripts/audit_argspec_gaps.cr|$OUTPUT_DIR/audit_argspec_gaps")
else
    echo -e "   ${BLUE}✓${NC} audit_argspec_gaps (up to date)"
fi
echo ""

# Build krikri-ssm-pipe (target-side pipe bridge for `synchronize:` over
# aws_ssm; uploaded to the target by the hidden __ssm_rsync_rsh mode, so
# it must exist next to krikri-playbook in bin/). Its bridge code lives
# in lib/krikri-aws-ssm-rsh, hence the lib/ scan.
echo -e "${YELLOW}🔨 Building krikri-ssm-pipe...${NC}"

if needs_rebuild "$OUTPUT_DIR/krikri-ssm-pipe" "krikri-ssm-pipe.cr" "src:*.cr" "lib:*.cr"; then
    MAIN_BUILDS+=("krikri-ssm-pipe|krikri-ssm-pipe.cr|$OUTPUT_DIR/krikri-ssm-pipe")
else
    echo -e "   ${BLUE}✓${NC} krikri-ssm-pipe (up to date)"
fi
echo ""

# Build differential_fuzz (dev-only differential sweep tool for the two
# Jinja evaluators; off by default since no shipped binary links it).
if [ "$BUILD_FUZZ" = true ]; then
    echo -e "${YELLOW}🔨 Building differential_fuzz...${NC}"
    if needs_rebuild "$OUTPUT_DIR/differential_fuzz" "scripts/differential_fuzz.cr" "src:*.cr" "lib:*.cr" \
        || [ "$(binary_flavor "$OUTPUT_DIR/differential_fuzz")" != "$BUILD_MODE" ]; then
        MAIN_BUILDS+=("differential_fuzz|scripts/differential_fuzz.cr|$OUTPUT_DIR/differential_fuzz")
    else
        echo -e "   ${BLUE}✓${NC} differential_fuzz (up to date)"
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
# binary below: they are controller-side action plugins as of 0.9.482, so
# normal task execution never dispatches them as modules - folding them
# into the fat binary would make it link the whole templating engine
# (debug/assert were the largest binaries in the tree) for a path that
# is no longer the normal one.
STANDALONE_PLUGINS=("debug" "assert" "fail" "set_fact" "pause")

# FAT_EXTRA_MODULES (OPUS_PERFORMANCE_IMPROVEMENTS.md item 2): plugins
# that belong IN the fat binary but don't fit the generator's
# uniform "`class XPlugin < BasePlugin` + `input = STDIN.gets_to_end`
# trailer" shape, so they are linked through a hand-written require +
# dispatch case instead. `facts` is the only one: its gathering body lives
# in src/krikri/plugin_helpers/facts_gatherer.cr, shared with the
# standalone plugins/facts.cr driver, so the one task that runs on every
# host in every play rides the persistent daemon (OPUS item 2).
FAT_EXTRA_MODULES=("facts")

# Every other plugin joins one fat binary instead of ~80 separate ones
# (all share that same shape, so each re-linking a private copy of the
# Crystal runtime was pure waste: 372 MB -> ~15 MB at 0.9.480).
FAT_PLUGINS=()
for plugin in "${PLUGINS[@]}"; do
    is_standalone=false
    for standalone in "${STANDALONE_PLUGINS[@]}"; do
        [ "$plugin" = "$standalone" ] && is_standalone=true && break
    done
    [ "$is_standalone" = false ] && FAT_PLUGINS+=("$plugin")
done

# FAT_PLUGINS drives hardlinking and staleness checks as well as source
# inclusion, so the extra modules join it here; the generator below skips
# them in its source-inclusion and dispatch loops and emits their
# hand-written equivalents instead.
FAT_PLUGINS+=("${FAT_EXTRA_MODULES[@]}")

# The sources the generator can splice with its uniform loops (FAT_PLUGINS
# minus the extras).
FAT_SPLICED=()
for plugin in "${FAT_PLUGINS[@]}"; do
    case " ${FAT_EXTRA_MODULES[*]} " in *" $plugin "*) continue ;; esac
    FAT_SPLICED+=("$plugin")
done

# Orphan prune: bin/ isn't version-controlled and nothing resets it, so a
# module deleted from plugins/ leaves its binary behind forever
# (0.9.3135's twelve removed ports left stale binaries that failed
# plugin_shared_libraries_test.cr, one linking libxml2). Nothing uploads an
# orphan - plugin_manager resolves names from the current set.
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

# Builds (only when actually stale) ONE busybox-style multi-call binary
# covering every FAT_PLUGINS name, dispatched at runtime by argv[0]'s
# basename (the generated file's trailer has the exact dispatch; the
# daemon path carries the module name in the wire protocol instead, since
# one daemon serves every module). Then hardlinks $PLUGINS_DIR/<name> for
# every FAT_PLUGINS name onto that one binary, so plugin_manager's
# get_local_plugin_path/upload_plugins_to_host/remote_plugin_target need
# ZERO changes: each name still resolves to a real, directly-executable
# file at the path they expect - it just shares one inode with ~80
# others.
#
# fat_plugin_needs_build is split out so the launch site can decide, in
# the main shell, whether to launch a compile at all (launch_bg takes
# the compile lock, and an up-to-date fat plugin must not wait for it).
# The generated file is the staleness "source": the generator only
# writes it inside a build, so it is older than a just-built binary and
# newer than everything the generator was fed.
fat_plugin_needs_build() {
    needs_rebuild "$PLUGINS_DIR/.fat-plugin" "plugins/.fat_plugin_generated.cr" "src:*.cr" "lib:*.cr" \
        || plugin_sources_newer "$PLUGINS_DIR/.fat-plugin" "${FAT_PLUGINS[@]}"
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
            for plugin in "${FAT_SPLICED[@]}"; do
                # Strips the shebang and everything from the shared STDIN
                # driver trailer onward (every plugin's trailer starts
                # with this exact line). Requires stay relative to
                # plugins/ since the generated file lives there too.
                sed -e '/^#!\/usr\/bin\/env crystal/d' \
                    -e '/^input = STDIN.gets_to_end/,$d' \
                    "plugins/$plugin.cr"
            done
            echo ''
            echo '# Dispatch table shared by both entry paths below: the one-shot path'
            echo '# (argv[0]-basename-selected, busybox-style) and the persistent'
            echo '# --daemon path (SUGGESTED_PERFORMANCE_IMPROVEMENTS.md item #15,'
            echo '# plugin_daemon.cr). #run_and_capture returns the JSON'
            echo '# String so the daemon path can frame the response itself; the'
            echo '# one-shot path just puts() it. An unrecognized name returns nil, so'
            echo '# each entry path keeps its own behavior: one-shot STDERR+exit(1),'
            echo '# daemon a failed JSON result (never exit the long-lived process over'
            echo '# one bad request - it fails just that ONE task).'
            echo 'module Krikri::FatPluginDispatch'
            echo '  def self.call(name : String, config : JSON::Any) : String?'
            echo '    case name'
            for plugin in "${FAT_SPLICED[@]}"; do
                # Basic-regex capture, not grep -oP (-P is GNU-only; BSD grep
                # rejects it). The superclass is not spelled out - plugins may
                # extend shared bases (docker_compose_v2* both subclass
                # ComposeV2BasePlugin); head -1 keeps one class per file.
                cls=$(sed -n 's/^[[:space:]]*class \([A-Za-z_][A-Za-z0-9_]*Plugin\) < .*/\1/p' "plugins/$plugin.cr" | head -1)
                echo "    when \"$plugin\""
                echo "      Krikri::$cls.new(config).run_and_capture"
            done
            # FAT_EXTRA_MODULES: hand-written (FactsGatherer.run returns the
            # same JSON string run_and_capture does).
            echo '    when "facts"'
            echo '      Krikri::FactsGatherer.run(config)'
            echo '    else'
            echo '      nil'
            echo '    end'
            echo '  end'
            echo 'end'
            echo ''
            echo '# Wire this binary'"'"'s dispatch table into the src-side indirection the'
            echo '# facts gatherer calls through: the gatherer lives in src/ (also'
            echo '# compiled into krikri-playbook, which has no plugin table), so'
            echo '# in-process fact modules dispatch via this registration'
            echo '# (in_process_module_dispatch.cr).'
            echo 'Krikri::InProcessModuleDispatch.handler = ->(name : String, config : JSON::Any) { Krikri::FatPluginDispatch.call(name, config) }'
            echo ''
            echo '# argv[0]'"'"'s basename picks the module for the one-shot path (the OS'
            echo '# sets PROGRAM_NAME to whichever hardlinked path was exec'"'"'d);'
            echo '# `--daemon` is a distinct invocation shape of this SAME binary,'
            echo '# not a new file to upload/dedupe.'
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

        # archive/mysql_db/postgresql_db need the partial-static libbz2
        # fix (see the bz2 comment near build_action_plugin below) - it
        # is harmless for the other modules. Skipped under --static (the
        # manual -Wl,-Bstatic conflicts with the global --static flag:
        # "attempted static link of dynamic object") and on Darwin
        # (Apple's linker rejects -Wl,-Bstatic, and the problem it works
        # around doesn't exist there).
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

# The 5 STANDALONE_PLUGINS are ONE busybox-style multi-call binary,
# $PLUGINS_DIR/.action-plugin, hardlinked under each name and dispatched
# by argv[0] exactly like the fat plugin. They used to be 5 separate
# builds each compiling the templating engine on its own (~26s after any
# src/ edit, 1.3GB peak each for debug/assert); one build of the union
# costs about as much as debug alone. Still kept apart from the fat
# binary so it does not link the templating engine. Not daemon-capable:
# plugin_manager only treats the .fat-plugin inode as such.
ACTION_BINARY="$PLUGINS_DIR/.action-plugin"
ACTION_NEEDS_BUILD=false
if needs_rebuild "$ACTION_BINARY" "plugins/.action_plugin_generated.cr" "src:*.cr" "lib:*.cr" \
    || plugin_sources_newer "$ACTION_BINARY" "${STANDALONE_PLUGINS[@]}"; then
    ACTION_NEEDS_BUILD=true
else
    echo -e "   ${BLUE}✓${NC} action plugin binary (up to date)"
fi

# archive/mysql_db/postgresql_db use the bz2 shard's real libbz2 C
# binding, which links -lbz2 dynamically by default - and
# libbz2.so.1.0 ships in Ubuntu's base image but NOT a minimal
# RHEL-family one (found live on a Rocky 9.6 target, 0.9.474: crash at
# plugin-execution time, before main() runs, even for a task never
# touching a .bz2 path). `-Wl,-Bstatic -lbz2 -Wl,-Bdynamic` statically
# links just libbz2 while leaving every other dynamic dependency
# untouched. Every one of these is in FAT_PLUGINS; the fat build
# applies the fix.


# build_action_plugin: compile the STANDALONE_PLUGINS multi-call binary
# (see ACTION_BINARY above). Each plugin source is spliced in minus its
# shebang and STDIN driver trailer (the same sed the fat plugin uses);
# the trailer itself becomes that plugin's entry def, so whatever a
# trailer does before `plugin.run` (debug and assert hydrate the unsafe
# registry first) is kept verbatim.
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
# binary and the stale action-plugin binary - independent `crystal build`
# invocations, capped by launch_bg, each with its own CRYSTAL_CACHE_DIR.
echo ""
for task in "${MAIN_BUILDS[@]}"; do
    IFS='|' read -r name source binary <<< "$task"
    launch_bg build_main_exec "$name" "$source" "$binary"
done
# The fat plugin is only launched when it is stale: an up-to-date build.sh
# must never reach launch_bg (which takes the compile lock). The else
# branch runs it in the main shell, where it prints "up to date" and does
# its cheap relink.
if fat_plugin_needs_build; then
    FAT_REBUILT=true
    launch_bg build_fat_plugin
else
    FAT_REBUILT=false
    build_fat_plugin
fi
if [ "$ACTION_NEEDS_BUILD" = true ]; then
    launch_bg build_action_plugin
fi
wait

# Report per-binary results, exiting on the first failure (later failures'
# compiler output is captured in $STATUS_DIR if it becomes relevant).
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
    echo -e "${GREEN}✅ $name built: $binary${NC}"
done

# bin/krikri and bin/krikri-vault are hardlinks of bin/krikri-playbook
# (multi-call, see ADHOC_BINARY above), re-made on every build - even the
# no-op one - so a bin/ from before krikri-vault existed still gets it.
for link_name in "$ADHOC_BINARY" "$VAULT_BINARY"; do
    if [ -f "$MAIN_BINARY" ] && [ "$(stat $STAT_INODE_FLAG "$link_name" 2>/dev/null)" != "$(stat $STAT_INODE_FLAG "$MAIN_BINARY")" ]; then
        ln -f "$MAIN_BINARY" "$link_name"
    fi
done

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
PLUGIN_COUNT=$((${#STANDALONE_PLUGINS[@]} + ${#FAT_PLUGINS[@]}))
if [ "$ACTION_NEEDS_BUILD" = true ] || [ "$FAT_REBUILT" = true ]; then
    echo -e "${GREEN}✅ $PLUGIN_COUNT plugins checked (${#STANDALONE_PLUGINS[@]} via action binary, ${#FAT_PLUGINS[@]} via fat binary; at least one rebuilt)${NC}"
else
    echo -e "${GREEN}✅ All $PLUGIN_COUNT plugins up to date${NC}"
fi
echo ""

# The .build-stamp sidecar is deprecated - provenance lives in the
# binaries themselves (`--build-details`). Remove a leftover from a
# pre-self-report build; only reached on a fully successful build.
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
