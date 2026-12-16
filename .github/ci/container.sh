#!/usr/bin/env bash
# Host side of the test container (see Containerfile). CI and a developer
# reproducing a CI failure run the same three commands:
#
#   .github/ci/container.sh start          # build the image and boot it
#   .github/ci/container.sh exec CMD...    # run CMD in it, as the test user
#   .github/ci/container.sh stop           # remove the container
#
# ENGINE=podman uses podman instead of docker. CI_CRYSTAL_CACHE (default
# ~/.cache/krikri-ci) is the compiler cache kept across runs. The checkout is
# mounted read-write and must be writable by uid 1000.
set -euo pipefail

ENGINE="${ENGINE:-docker}"
IMAGE="localhost/krikri-test:local"
NAME="${CI_CONTAINER_NAME:-krikri-test}"
WORKDIR=/__w/krikri
here="$(cd "$(dirname "$0")" && pwd)"
repo="$(cd "$here/../.." && pwd)"

# setpriv, not systemd-run's --uid: that drops the supplementary groups, and
# without the sudo group even a same-user `sudo` is refused.
#
# Every command gets a systemd scope of its own: a plain `exec` leaves the
# process in the container's cgroup root, and cgroup v2 then cannot delegate
# controllers below it, so the nested podman cannot start containers.
# KRIKRI_TEST_TMPDIR is short on purpose: real ansible-playbook (run by the
# capture tool spec) binds a unix socket below TMPDIR, capped at 108 bytes.
run_in() {
  "$ENGINE" exec -w "$WORKDIR" \
    -e HOME=/home/krikrici -e USER=krikrici \
    -e XDG_RUNTIME_DIR=/run/user/1000 \
    -e DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1000/bus \
    -e CI -e GITHUB_ACTIONS -e CRYSTAL_CACHE_DIR=/cache \
    -e KRIKRI_TEST_TMPDIR=/var/tmp/k \
    -e KRIKRI_DOCKER_TESTS -e KRIKRI_STALL_SECONDS -e KRIKRI_TEST_SHARDS \
    "$NAME" systemd-run --scope --quiet --collect -p TasksMax=infinity \
    -- setpriv --reuid=krikrici --regid=krikrici --init-groups -- "$@"
}

case "${1:-}" in
  start)
    cache="${CI_CRYSTAL_CACHE:-$HOME/.cache/krikri-ci}"
    mkdir -p "$cache"
    "$ENGINE" build -t "$IMAGE" -f "$here/Containerfile" "$here/.."
    if [ "$ENGINE" = podman ]; then
      init_opts=(--systemd=always --userns=keep-id:uid=1000,gid=1000 --user root
        --pids-limit=-1)
    else
      sudo chown -R 1000:1000 "$cache"
      init_opts=(--cgroupns=private --tmpfs /run --tmpfs /run/lock)
    fi
    # /lib/modules: the modprobe specs read the running kernel's module list.
    # The volume keeps the nested podman's storage off the overlay root.
    "$ENGINE" run -d --name "$NAME" --privileged "${init_opts[@]}" \
      -v "$repo:$WORKDIR" -v "$cache:/cache" \
      -v /lib/modules:/lib/modules:ro \
      -v /home/krikrici/.local/share/containers \
      "$IMAGE" /sbin/init >/dev/null
    # systemd-run below needs a booted system.
    i=0
    # ("degraded" is normal in a container, and exits non-zero.)
    until state=$("$ENGINE" exec "$NAME" systemctl is-system-running 2>/dev/null) ||
      [ "$state" = degraded ]; do
      i=$((i + 1))
      if [ "$i" -gt 300 ]; then
        echo "the container did not finish booting" >&2
        exit 1
      fi
      sleep 0.2
    done
    # No cloud metadata service, as on a dev box: CI's runners have one (Azure),
    # whose 404s ec2_metadata_facts takes for an empty but successful answer.
    "$ENGINE" exec "$NAME" ip route add unreachable 169.254.169.254/32
    # Wait for the user's session bus and podman socket, then provide the
    # image testing/test-docker-quick.yml expects to find already present
    # (any image that can `sleep` will do).
    run_in sh -c '
      i=0
      until [ -S "$XDG_RUNTIME_DIR/bus" ] && [ -S "$XDG_RUNTIME_DIR/podman/podman.sock" ]; do
        i=$((i + 1))
        if [ "$i" -gt 300 ]; then
          echo "session bus or podman socket did not appear" >&2
          exit 1
        fi
        sleep 0.2
      done
      podman pull -q docker.io/library/busybox:latest
      podman tag docker.io/library/busybox:latest localhost/krikri-playbook-compat:latest
    '
    ;;
  exec)
    shift
    run_in "$@"
    ;;
  stop)
    "$ENGINE" rm --force --volumes "$NAME"
    ;;
  *)
    echo "usage: $0 start|exec CMD...|stop" >&2
    exit 2
    ;;
esac
