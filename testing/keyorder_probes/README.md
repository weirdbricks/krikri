# Key-order probe roles

Probe roles for the `krikri-role-tester keyorder` subcommand (in
`../krikri-role-tester`): they run against a real Atlantic.net Ubuntu 22.04
VM with both `ansible-core` (2.19.11) and krikri-playbook, and capture
**the order of top-level keys in each module's registered result**.
Ansible does not guarantee result dict key order, but whatever order each
engine emits is a real observable difference, and this is what the
`keyorder` comparer diffs.

## The convention (the comparer depends on it exactly)

Every probed case is a task pair:

```yaml
- name: <human description>
  <module>:
    ...
  register: r
  ignore_errors: true        # so a failure shape is captured without aborting

- name: Report <module>_<case>
  ansible.builtin.debug:
    msg: "KEYORDER|<module>_<case>|{{ r | to_json }}"
```

- Probe name is always `<module>_<case>`, e.g. `user_create`, `user_exists`,
  `user_remove`. Helper (non-probed) tasks that are registered anyway emit
  `KEYORDER|<module>_helper_*|...` lines so round logs stay explainable;
  the comparer can ignore them.
- `ignore_errors: true` is set on **every** probed task (not just expected
  failures) so one broken case never aborts the remaining probes; for
  success cases it changes nothing about the registered result.
- Every probed task is immediately followed by the matching debug line.
- Every case is self-contained (create -> probe -> probe again -> remove)
  with `kop_`-prefixed unique names, so the role is safe to run twice in a
  row (the tester runs cold then warm on each engine).
- Storage probes run inside a `block:` with an `always:` teardown, so a
  mid-role failure still cleans up loop devices, VGs, pools and mounts.

Per module we probe at least: a changing run, an already-in-state
(idempotent) run, and where cheap a check-mode run (`check_mode: true`) and
a failure run.

## Roles and the module -> role map

All run as root on a fresh Atlantic.net VM - Ubuntu 22.04 except `kop_rocky`
(Rocky Linux 9; see its row).

| Role | Modules probed | Notes |
|---|---|---|
| `kop_accounts` | `ansible.builtin.user`, `ansible.builtin.group`, `ansible.posix.authorized_key`, `ansible.builtin.known_hosts` | embedded throwaway ed25519 key |
| `kop_kernel` | `ansible.posix.sysctl` (vm.swappiness only, `reload: true`, no `sysctl_file`), `ansible.builtin.mount_facts` (read-only), `community.general.modprobe` (`dummy` module) | if `dummy` is unavailable on the kernel, `modprobe_load`/`modprobe_exists` fail and are captured as-is (the module itself is still exercised) |
| `kop_firewall` | `community.general.ufw` | installs ufw via apt; forces `state: disabled` first and never `state: enabled`, so SSH can't be locked out; only adds/deletes an allow rule for 8080/tcp |
| `kop_storage` | `community.general.lvg`, `community.general.lvol`, `community.general.parted`, `ansible.builtin.mount` (tmpfs mount/unmount only) | loop devices from sparse files under `/var/tmp` created and detached by the role |
| `kop_pkg_misc` | `ansible.posix.synchronize`, `ansible.builtin.subversion`, `community.general.apache2_module`, `community.crypto.openssl_csr_info` | synchronize copies between two `/var/tmp` dirs in push mode, delegated to the host itself (`delegate_to: inventory_hostname`) so rsync reads and writes on the host and never needs the controller; subversion checks out from a local `svnadmin create` repo; apache2 (harmless modules: headers/rewrite/proxy_http) is installed via apt first; openssl_csr_info queries a generated CSR |
| `kop_rocky` | `ansible.posix.selinux`, `ansible.posix.seboolean`, `community.general.sefcontext`, `community.general.seport`, `ansible.posix.firewalld` | Rocky Linux 9 only (needs a real SELinux/firewalld host; see `queue_rocky.txt`). SELinux is never set to `disabled` and never switched to `enforcing` from permissive - the `state: enforcing` probe and the cleanup restore only run when the host booted enforcing (`getenforce` guard via helper + `set_fact` + `when:`). firewalld is started first, the ssh service and the default zone are never touched, and every added rule (http service, 8789/tcp port, rich rule) is removed again; sefcontext/seport use throwaway paths (`/srv/kop_web(/.*)?`) and port 8789/tcp on `http_port_t` |
| `kop_misc2` | `community.general.easy_install`, `community.docker.current_container_facts`, `community.libvirt.virt_net` | easy_install installs `python3-setuptools` via apt first and probes `easy_install3` (easy_install is deprecated - whatever the host lets it do, including failures, is captured); current_container_facts is read-only (on a bare VM it just reports not-in-container facts); virt_net installs `libvirt-daemon-system` + `python3-libvirt` + `python3-lxml`, starts libvirtd, then defines/starts/stops a tiny NAT network (`10.99.99.0/24`, `command: define` with inline XML) with idempotent/check/failure probes, and undefines everything in cleanup |
| `kop_docker` | `community.docker.docker_container`, `docker_network`, `docker_image` | Ubuntu 22.04; installs `docker.io` + `python3-docker` via apt and pulls `alpine:3.19`. Probes check-mode `create_parameters`, list options with comma elements (`command`/`entrypoint`), stop/remove idempotency and the failure shapes (missing image, unsupported param, no image). Everything is `kop_`-prefixed and removed again |
| `kop_ufw_active` | `community.general.ufw` with `state: enabled` combined with a rule / default / logging in one task | Ubuntu 22.04; ENABLES ufw (unlike `kop_firewall`), so it adds `allow 22/tcp` first and does `ufw --force reset` before and after. Found (round 999010/999020): krikri ran only `ufw -f enable` and dropped the rule/default/logging commands Ansible runs after it |
| `kop_iptables` | `ansible.builtin.iptables` with real mutation | Ubuntu 22.04; every rule lives in a custom chain `KOP_TEST` created/deleted via `chain_management`; INPUT/OUTPUT/FORWARD and all policies are never touched and no rule involves port 22, so SSH cannot be locked out; flush + chain delete also run in `always:` teardown. Probes chain create/create-again/append/append-again (with `comment:`)/`tcp_flags`+`match` rule/check-mode append/delete/nonexistent-jump-target failure/flush/chain delete. First iptables coverage in the keyorder probes - earlier roles only touch the firewall stack indirectly through ufw |
| `kop_apt_fail` | `ansible.builtin.apt` mutating failure paths | Ubuntu 22.04; install of a nonexistent package, `bash=0.0.0` pinned nonexistent version, remove of a nonexistent package (ok/no change), `deb:` at a nonexistent path, `state: fixed` on a healthy system (ok), and `update_cache` against a bogus `/etc/apt/sources.list.d/kop-bogus.list` entry dropped by the role and removed again in `always:`. Captures apt's failure-result shapes (KNOWN_MISSING: matched to Ansible's command construction but never verified end-to-end) |
| `kop_docker_build` | `community.docker.docker_image_build` | Ubuntu 22.04; installs `docker.io` + `python3-docker` + `python3-requests`, then runs fake daemons on unix sockets that answer ping/version and fail every other call (500/404 JSON) to exercise the SDK-error path, then repeats some probes with the real `docker-buildx` plugin installed |
| `kop_docker_invalidrepo` | `community.docker.docker_image_build` | Ubuntu 22.04; real docker CLI/daemon + static `docker-buildx` plugin; probes scheme-bearing and registry-qualified bad-index names to exercise the `InvalidRepository`/invalid-index wraps |
| `kop_pg_timeout` | `community.postgresql.postgresql_query`, `community.postgresql.postgresql_db` | Ubuntu 22.04; installs `python3-psycopg2`, starts a TCP listener that accepts the connection but never answers, and probes `connect_params.connect_timeout` vs `PGCONNECT_TIMEOUT` precedence (plus a blackhole address and a `postgresql_db` timeout) |
| *(not probed)* | krikri's `py_module` runner | **deliberately skipped**: `py_module` is not a Ansible module - it is krikri's transport for role-private custom `library/*.py` modules. Ansible invokes such a module by its own name, so there is no matching `py_module` result shape to diff key order against. |

Note that several of these modules live in collections
(`ansible.posix`, `community.general`, `community.crypto`); the probed set
still matches krikri's supported-module list (`plugins/*.cr` has all of
them except the deliberately skipped `py_module` runner).

## Queueing a round

Queue file: `queue.txt` in this directory. Queue files take absolute paths
and `krikri-role-tester` does not expand environment placeholders, so the
queue files here spell this repo checkout's root as `$KRIKRI_ROOT`. Expand it
first (`KRIKRI_ROOT` set to the checkout root):

```
sed "s|\$KRIKRI_ROOT|$KRIKRI_ROOT|g" testing/keyorder_probes/queue.txt > /tmp/kop_queue.txt
```

```
local:$KRIKRI_ROOT/testing/keyorder_probes/kop_accounts
local:$KRIKRI_ROOT/testing/keyorder_probes/kop_kernel
local:$KRIKRI_ROOT/testing/keyorder_probes/kop_firewall
local:$KRIKRI_ROOT/testing/keyorder_probes/kop_storage
local:$KRIKRI_ROOT/testing/keyorder_probes/kop_pkg_misc
```

Run it (Atlantic.net only, keep inside the account's 22-concurrent-host
budget shared with any other running batches):

```
../krikri-role-tester/bin/krikri-role-tester run /tmp/kop_queue.txt \
  --backend atlantic --os ubuntu --atlantic-hosts N \
  --results-dir ~/scratch/krt-results --round-start <N>
```

Both the `local:` queue form and the `keyorder` subcommand are implemented in
`../krikri-role-tester`; see its README there.

### Rocky Linux 9 round (`kop_rocky`)

`kop_rocky` needs an SELinux/firewalld-capable RHEL-family host, so it gets
its own queue file, `queue_rocky.txt`, with an explicit backend/OS suffix on
the line (the rest of this directory targets Ubuntu):

```
local:$KRIKRI_ROOT/testing/keyorder_probes/kop_rocky atlantic rocky
```

Expand it the same way (`sed ... queue_rocky.txt > /tmp/kop_queue_rocky.txt`)
and run it with `--os rocky`:

```
../krikri-role-tester/bin/krikri-role-tester run /tmp/kop_queue_rocky.txt \
  --backend atlantic --os rocky --atlantic-hosts N \
  --results-dir ~/scratch/krt-results --round-start <N>
```
Additional queue files can round up a subset of the roles without re-running
the whole set. `queue_misc2.txt` currently holds just the `kop_misc2` line:

```
local:$KRIKRI_ROOT/testing/keyorder_probes/kop_misc2
```

Run it the same way as `queue.txt` above (expand with `sed` first, then
`../krikri-role-tester/bin/krikri-role-tester run /tmp/kop_queue_misc2.txt --backend atlantic ...`).

`queue_ufw_active.txt`, `queue_docker.txt`, `queue_docker_build.txt`,
`queue_iptables.txt`, `queue_apt_fail.txt` and `queue_pg_timeout.txt` follow
the same one-role-per-file pattern for `kop_ufw_active`, `kop_docker`,
`kop_docker_build`, `kop_iptables`, `kop_apt_fail` and `kop_pg_timeout`
respectively (one `local:$KRIKRI_ROOT/...` line each, same expand-then-run
command shape). `kop_docker_invalidrepo` has no dedicated queue file.

## Local validation status

Validated locally on the dev laptop (no root, no real kernel):

- `ansible-playbook --syntax-check` (2.19.11) over the roles listed in
  `syntax_check.yml` - pass.
- krikri-playbook parse/syntax check (`--syntax-check` and `--list-tasks`)
  over the same wrapper - pass, task list matches Ansible. (krikri's
  `--list-tasks` output omits the `role : ` prefix on block-nested task
  names - a display quirk, pre-existing via `kop_storage`; modulo that
  prefix the 429 task lines are identical.)
- `ansible-lint` over the roles (run from inside this directory so
  `.ansible-lint` applies; the deliberate per-probe `ignore_errors` is
  skipped there) - pass, including `kop_iptables` and
  `kop_apt_fail`.
- `kop_iptables` and `kop_apt_fail` are validated by the same
  three static checks only (no smoke coverage; snapd, iptables mutation and
  apt failure paths all need a real root VM - exactly what the Atlantic.net
  round provides).

`kop_rocky` (Rocky-only) was validated with the same three static checks
(`--syntax-check`/`--list-tasks` over `syntax_check.yml` on both engines,
with matching task lists, and `ansible-lint` - pass). It has **no local
smoke coverage at all**: every module it probes needs a real kernel with
SELinux and/or firewalld running (rootless containers can't do either), so
all of its probes are untested-locally and the Atlantic.net Rocky round is
their first real run:

- `selinux`/`seboolean`/`sefcontext`/`seport` - libselinux/libsemanage
  userspace plus a real SELinux-enabled kernel.
- `firewalld` - the firewalld daemon and its D-Bus API (`python3-firewall`).

Smoke-tested in a rootless podman `ubuntu:22.04` container as root with
`ansible_connection=local` (`smoke_wrapper.yml` + `smoke_inside.sh`, run
twice to mimic cold/warm). The smoke script installs `ansible-core` 2.17.8
via pip (jammy's apt `ansible` is ancient 2.10.8, and its `python3-libcloud`
dependency can fail to unpack in overlayfs - harmless for the probes) plus
the `ansible.posix`, `community.general` and `community.crypto`
collections. Result: both runs rc=0, `failed=0`, identical 53-probe
KEYORDER set both runs (`ignored=8` = the deliberate failure probes):

- `kop_accounts` in full (user/group/authorized_key/known_hosts are all
  container-safe; the role creates `~/.ssh` first because a bare container
  root has none).
- `kop_pkg_misc` in full: synchronize (rsync local-to-local, source
  delegated to the host itself, so rsync runs entirely on the host), subversion (local svnadmin repo),
  apache2_module, openssl_csr_info.
- `kop_misc2` (easy_install, current_container_facts) via its own
  `kop_misc2/smoke_wrapper.yml` +
  `kop_misc2/smoke_inside.sh` (containers named `kp-misc2-*`, removed after
  the run; apt-installs `python3-setuptools`, `python3-lxml` and
  the community.general/community.docker/community.libvirt collections).
  Result: both runs rc=0, `failed=0`, identical 39-probe KEYORDER set both
  runs. Inside the container the virt_net probes all fail (no libvirtd
  socket) and are ignored - that is the expected container shape, the real
  shapes come from the Atlantic.net round. easy_install may record failures
  depending on what the deprecated `easy_install3` tool can still fetch
  from PyPI - those are captured as-is by design.

NOT smoke-tested locally (kernel-dependent; need a real root VM, exactly
what the Atlantic.net round provides):

- `kop_kernel` in full (sysctl, modprobe need the real kernel; mount_facts
  needs real mounts).
- `kop_firewall` in full (ufw manipulates iptables/ufw state).
- `kop_storage` in full (losetup/LVM/parted/mount need a real kernel
  and loop-device privileges; tmpfs mounts fail in a rootless container).
- `kop_misc2`'s `virt_net` probes (libvirtd and its dnsmasq-driven NAT
  networking do not work in a rootless container - exactly what the
  Atlantic.net round provides).

## Files

- `kop_*/tasks/main.yml` - the probe roles.
- `roles/` - symlinks to the nine roles listed in `syntax_check.yml` (both
  ansible-playbook and krikri-playbook resolve roles next to the playbook, so
  the wrapper playbooks need no `ANSIBLE_ROLES_PATH`).
- `syntax_check.yml` - wrapper for `--syntax-check`/`--list-tasks` over
  `kop_accounts`, `kop_kernel`, `kop_firewall`, `kop_storage`,
  `kop_pkg_misc`, `kop_rocky`, `kop_misc2`, `kop_iptables` and
  `kop_apt_fail`; `kop_docker`, `kop_ufw_active`, `kop_docker_build`,
  `kop_docker_invalidrepo` and `kop_pg_timeout` are not listed there.
- `smoke_wrapper.yml` + `smoke_inside.sh` - rootless-podman smoke test for
  the container-safe roles (containers named `km-probes-*`, removed after
  the run).
- `queue.txt` - the five `local:` queue lines for `krikri-role-tester run`.
- `queue_rocky.txt` - the `local:` queue line for the Rocky Linux 9
  `kop_rocky` round (backend/OS suffix: `atlantic rocky`).
- `queue_ufw_active.txt`, `queue_docker.txt`, `queue_docker_build.txt`,
  `queue_iptables.txt`, `queue_apt_fail.txt`, `queue_pg_timeout.txt` -
  one-role queue files for their same-named roles.
- `queue_misc2.txt` - queue file holding only the `kop_misc2` role (see
  "Queueing a round" above).
- `kop_misc2/smoke_wrapper.yml` + `kop_misc2/smoke_inside.sh` - rootless-
  podman smoke test for kop_misc2's container-safe modules
  (easy_install, current_container_facts; virt_net is not
  container-runnable).
