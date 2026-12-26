#!/bin/bash
# Runs krikri against real ansible-core on a Mac (macos-test.yml runs it on
# GitHub's runners; nobody here has one). Each check runs both engines from
# the same directory and compares what they print or gather.
#   scripts/macos_parity.sh [local|ssh ...]     default: local
# `ssh` needs a key login to 127.0.0.1 and covers the plugin upload.
# /bin/bash on macOS is 3.2: no associative arrays, no mapfile.
set -u
repo=$(cd "$(dirname "$0")/.." && pwd)
krikri=${KRIKRI_PLAYBOOK:-$repo/bin/krikri-playbook}
real=${REAL_ANSIBLE_PLAYBOOK:-ansible-playbook}
out=${MACOS_PARITY_OUT:-$repo/macos-parity}
modes=${*:-local}
fixtures=$repo/testing/macos
python=$(command -v python3)
fails=0
mkdir -p "$out"

export ANSIBLE_NOCOLOR=1 ANSIBLE_HOST_KEY_CHECKING=False
# The cryptography package warns on import; that is not ansible output.
export PYTHONWARNINGS="ignore:DSA is deprecated"
# Real ansible forks workers, which the Objective-C runtime can abort.
export OBJC_DISABLE_INITIALIZE_FORK_SAFETY=YES
unset ANSIBLE_GATHERING ANSIBLE_CACHE_PLUGIN ANSIBLE_CACHE_PLUGIN_CONNECTION

check() { # name, status
  if [ "$2" -eq 0 ]; then echo "PASS $1"; else echo "FAIL $1"; fails=$((fails + 1)); fi
}

# What the facts are read from, to work on them without a Mac.
mkdir -p "$out/sources"
for command in "sysctl hw machdep kern" "ifconfig -a" "route -n get default" \
  "route -n get -inet6 default" "system_profiler SPHardwareDataType" vm_stat \
  "sw_vers" "uname -a" "hostname" "mount" "netstat -i -n"; do
  $command > "$out/sources/$(echo "$command" | tr ' /' '__')" 2>&1
done

for mode in $modes; do
  case $mode in
    local) inventory="mac ansible_connection=local ansible_python_interpreter=$python" ;;
    ssh) inventory="mac ansible_host=127.0.0.1 ansible_python_interpreter=$python" ;;
    *) echo "unknown mode: $mode" >&2; exit 2 ;;
  esac
  echo "$inventory" > "$out/inventory.$mode"

  for engine in real krikri; do
    bin=$real; [ $engine = krikri ] && bin=$krikri
    rm -rf "$fixtures/work"; mkdir -p "$fixtures/work"
    tar -C "$fixtures/tree" -czf "$fixtures/work/in.tgz" one.txt
    (cd "$fixtures" && "$bin" -i "$out/inventory.$mode" modules.yml) \
      > "$out/modules.$mode.$engine.raw" 2>&1 < /dev/null
    code=$?
    # Job ids are random and how often a poll lands is timing.
    grep -v '^ASYNC ' "$out/modules.$mode.$engine.raw" > "$out/modules.$mode.$engine"
    echo "exit code $code" >> "$out/modules.$mode.$engine"
    FACTS_OUT=$out/facts.$mode.$engine.json "$bin" -i "$out/inventory.$mode" "$fixtures/facts.yml" \
      > "$out/facts.$mode.$engine.log" 2>&1 < /dev/null
  done
  rm -rf "$fixtures/work"

  diff -u "$out/modules.$mode.real" "$out/modules.$mode.krikri" > "$out/modules.$mode.diff"
  check "modules ($mode)" $?
  head -150 "$out/modules.$mode.diff"
  "$python" "$repo/scripts/macos_facts_diff.py" \
    "$out/facts.$mode.real.json" "$out/facts.$mode.krikri.json" > "$out/facts.$mode.diff" 2>&1
  check "facts ($mode)" $?
  cat "$out/facts.$mode.diff"
done

echo "$fails check(s) failed"
[ "$fails" -eq 0 ]
