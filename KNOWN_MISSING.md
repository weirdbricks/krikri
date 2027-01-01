# Known Missing / Known Limits

The goal is 100% behavioral compatibility with `ansible-playbook`, verified against Ansible runs
rather than assumed, for **core (`ansible.builtin`) modules**. A community module explicitly promoted
to supported owes the same bar; a divergence rooted in an **unsupported** one isn't tracked (see
`krikri-role-tester`'s `COMMUNITY_MODULE_MISSING` classification and `SUPPORTED_COMMUNITY_MODULES`).

**Open gaps (defects with an unknown or unfinished fix) live in
[GitHub issues](https://github.com/weirdbricks/krikri/issues)**, not in this file. Fixes close them
with `Fixes #N` in the commit; round narrative lives in `git log` (e.g.
`git log --all --grep=auth_socket`), and per-role status lives in the role-tester's stats db
and `logs___*` round directories.

This file holds **Deliberate limits** (below): decisions already made, with the reasoning attached;
nothing here is waiting on anyone. An item that turns out to be a defect becomes an issue and is
deleted from here.

## Test-suite environment notes

- The Docker plugin tests (`docker_compose_v2`, the `--check` mode Docker end-to-end test) talk to the
  user's podman API socket. If `podman.socket` is "listening" but `/run/user/$UID/podman/podman.sock`
  is missing (seen after a tmpfiles sweep), run `systemctl --user restart podman.socket`.
- One `statvfs` test can flake under parallel workers (passes alone).
- The live PostgreSQL/MySQL tests need throwaway servers; `scripts/db_tests.sh` starts
  postgres (the major its own host `pg_dump` speaks, so the CLI dump/restore smoke test can
  use it) on 127.0.0.1:15432 and mysql:8.4 on 127.0.0.1:33306, runs the live
  suites and tears them down (they skip silently without a server, so use the script
  rather than a bare `scripts/minitest.sh` when touching the DB drivers).
- The PostgreSQL CLI smoke test (`test/integration/cli_live_daemon_test.cr`, the `test-postgresql-quick.yml`
  fixture) dumps and restores through the host's `psql`/`pg_dump`/`pg_restore`, so it needs a
  server **no newer than the host's pg_dump major** (`pg_dump` aborts on a newer server - real
  `ansible-playbook` fails that task identically, #2659) and pends otherwise. An ad-hoc server
  brought up by hand (`podman run postgres:17` on a 16.x client box) is the usual way to hit it.
- `docker_image_build`'s nonexistent-`path` test skips where `docker` is podman's shim.
- The `1961-mysql-connect-timeout` corpus case replays against `192.0.2.1:3306` (RFC 5737
  TEST-NET-1) and needs that address to BLACKHOLE: a host whose egress REJECTS it (ICMP
  unreachable / RST) fails the replay with the errno wording instead of `(timed out)`, which
  is the environment, not a wording bug.
- **A machine that runs out of disk space diverges by runtime footprint, not by behavior.** When a
  role fills the disk mid-run, each engine fails at whatever its own runtime writes next - ansible's
  python-apt cache save (`apt.Cache()`) and module payload transfer, krikri's plugin upload - with
  that runtime's own error text, and krikri does not imitate ansible's transport or cache internals.
  The outputs can never be byte-identical there, so a full-disk divergence is environment, not a gap:
  krikri #1369 (closed as an ansible artefact: "with disk space, output/exit code match byte for
  byte") and krikri #1355 (same root cause: `webarchitect609.k8slens` drove the microvm guest's 2.5G
  root fs to exactly zero free bytes mid-install). `krikri-role-tester`'s microvm backend now grows
  every guest disk to 10G so rounds stop landing on that knife edge; only chase a divergence that
  reproduces with disk room.

## Deliberate limits (decided, not defects)

Do not re-litigate without new evidence - and if new evidence turns up, open an issue rather than
arguing with the note in place.

### `ansible_shell_type` is validated; `ansible_shell_executable` is honored on SSH; `ansible_remote_tmp` is a no-op

Real builds a shell plugin for every connection a task makes and hands the module payload to that
shell. This engine has no shell plugin layer: a module is a compiled binary exec'd directly, locally
or over the connection's own command path, so there is no remote Python interpreter and no remote
temp tree under a per-task `ansible-tmp-*` directory.

- **`ansible_shell_type` is validated, not ignored (issue #2879).** Real resolves the value verbatim
  against shell plugin FILENAMES (`ansible/plugins/loader.py`'s `get_shell_plugin`, called from
  `ConnectionBase.__init__` for every connection), case-sensitively and with no alias table, so
  `nonsense`, `SH` and even `bash`/`zsh`/`dash` all fail with
  `Task failed: Could not find the shell plugin required (<value>).` (`COMPATIBLE_SHELLS` only
  applies when no type is given and an executable has to name the family). krikri now fails a task
  the same way, with the same collapsed `[ERROR]` block over the task's Origin, at the point real
  builds the connection: after `when:` and arg finalization, before the action plugin runs, for the
  implicit Gathering Facts task and fired handlers too. `failed_when: false` cannot rescue it (it is
  raised before a result exists) while `ignore_errors: true` still can - both verified against
  2.21.6. The default (unset/empty) and `sh` still run; there is no other shell family to run,
  because the only other names real resolves are `cmd`/`powershell`, Windows shells this engine does
  not ship (`Linux shells only`, issue #1695), which fail with
  `Task failed: the shell plugin '<value>' cannot be executed by krikri-playbook (Windows shells are
  not supported)`. AWS SSM keeps its own documented Windows refusal instead
  (`SsmSettings#windows_target?`).
- **`ansible_shell_executable` is honored on SSH connections (issue #3048).** Real wraps every
  low-level remote command as `<executable> -c <quoted>`, with `C.DEFAULT_EXECUTABLE` (`/bin/sh` or
  `ANSIBLE_EXECUTABLE` / `[defaults] executable`) when no variable sets it. krikri's SSH transport
  now wraps remote commands, stdin-fed scripts (`<shell> -s`) and the persistent daemon launch the
  same way, so `ansible_shell_executable=/bin/bash` retargets them and the default `/bin/sh` matches
  real rather than the old hardcoded bash. The local connection still execs its compiled plugin
  binaries directly, so there `ansible_shell_executable` is accepted without retargeting the
  module process (the `shell:` module keeps its own `/bin/sh` or `executable:` argument, and
  `command:` never runs a shell).
- **`ansible_remote_tmp` is accepted and ignored on every connection (issue #2879).** Real expands
  it on the target and creates `ansible-tmp-<time>-<pid>-<rnd>` under it, so
  `ansible_remote_tmp=/nonexistent/...` goes UNREACHABLE with `Failed to create temporary directory
  ... exited with result 1`. This engine creates no per-task remote temp directory for a module
  (plugin binaries are pre-uploaded; its own staging directories are separate and driven by its
  upload protocol), so there is nothing to relocate and nothing to fail.

A user cannot expect: a module to run under a shell family other than `sh`; `ansible_remote_tmp` to
relocate anything; `ansible_shell_executable` to retarget a LOCAL module process; or a bad path in
`ansible_remote_tmp` to fail a local task the way real's temp-directory creation does.

### AWS SSM connections: deliberate v1 limits

`ansible_connection=aws_ssm` (and the `amazon.aws.`/`community.aws.` spellings) is a native
transport: no AWS CLI, no `session-manager-plugin`, no S3 bucket. The entries below are decided for
v1, and they are not all the same kind of thing: no S3, no port forwarding and no SSH-over-SSM are
**non-goals** (the issue exists to avoid them), and no Windows is an **unsupported capability**
that fails cleanly instead of half-working.

- **S3 is never used, by design - it is not an unimplemented plugin feature.**
  `ansible_aws_ssm_bucket_name`, `ansible_aws_ssm_plugin` and the S3 addressing options are
  accepted and ignored with a one-time warning so existing inventories keep working; files and
  plugins always travel over the session itself.
- **`ansible_user` is not a login user.** The session runs as the SSM document's run-as user
  (`ssm-user` for a standard shell document). `become`/`become_user` is the only way to switch
  privileges, matching Ansible's own plugin note.
- **Linux shells only, and Windows will not be added (not planned, issue #1695).** A PowerShell
  `ansible_shell_type` or Windows `ansible_os_family`/`ansible_system` fails before a session is
  opened; krikri has no winrm/psrp transport either. Those two names (bare, `ansible.builtin.` or
  `ansible.legacy.` spelling) are refused as unsupported connection plugins - `Task failed: the
  connection plugin 'winrm' cannot be executed by krikri-playbook (Python connection plugins are
  not supported)` - instead of being mapped onto ssh, which dialled the Windows host over a
  protocol it does not speak and surfaced a misleading ssh error (issue #2881). The reference
  plugin needs a separate PowerShell command executor, S3 staging to avoid pty echo, and a
  Windows module set - a transport-sized feature with no Linux-fleet user behind it, so it is
  out of scope rather than pending.
- **No port forwarding, no SSH-over-SSM (`AWS-StartSSHSession`), no smux** - non-goals, not
  missing branches.
- **`async:` works, with the session as the job's lifetime.** A launched worker is detached
  (`nohup` + `setsid` when the target has it, stdin `/dev/null`) and writes the usual
  `~/.ansible_async/<jid>` status file, so `poll:` and a later `async_status:` behave as they do
  over ssh; `async_status: mode: cleanup` removes the status, args and sidecar files (the args
  file and a become-password wrapper are created 0600). Verified on a real target (issue #1693):
  the agent does **not** reap a detached child when the session ends - jobs outlived both an
  explicit `TerminateSession` and an agent-closed idle session (a bare `&` child survived the
  terminate run too, though only the nohup/setsid forms are pinned by a test). A job therefore
  outlives its session and is stopped only by something that kills the process itself (instance
  stop/reboot, agent restart, OOM, a manual kill). What is *not* implemented is a controller-side
  kill on `async:`
  timeout (same as the ssh path): the task reports `Timeout exceeded` and the worker keeps going.
- **`synchronize:` works, push and pull.** The controller's own rsync runs unchanged; its hidden
  `__ssm_rsync_rsh` mode opens the host's session and starts the target's `rsync --server` under
  `krikri-ssm-pipe`, a small Crystal bridge uploaded once per host (content-hashed name) that gives
  the server real pipes. The bridge exists because a raw-mode pty still stalls rsync's binary
  startup handshake; the pty carries the bytes, the pipes carry the protocol. Both directions are
  length-framed: the helper's input to the bridge carries an explicit end-of-input frame (a pty has
  no EOF to send, and rsync's server waits for its stdin to close), and the bridge pads its output
  frames because the real agent's output path holds back a chunk tail of at most three bytes that
  starts with a high byte (`>= 0x80`) and loses it at stream end - exactly the shape of rsync's
  handshake messages, which would otherwise stall the transfer. The remote exit status is read
  from a status file the runner's EXIT trap writes, picked up over a fresh session (the agent
  delivers no `ExitCode` payload for every session). Limits: the target
  needs `bash` and a writable, exec-capable `/var/tmp` (the bridge lives in the same hardened
  per-user staging tree as the plugin binaries, not `/tmp`); the remote rsync's stderr is captured
  to the staging tree and echoed on failure only (errors carried
  by the rsync protocol still reach the client); ssh-only synchronize options (`private_key`,
  `dest_port`, `verify_host`, `use_ssh_args`, `ssh_connection_multiplexing`) have no meaning and no
  effect. A `delegate_to:` shape that would make rsync dial the SSM host over ssh fails cleanly. The
  bridge is the controller build, so a foreign-arch target is not supported yet: there is no
  automatic bridge arch selection (the module binaries' `plugins-<arch>/` mechanism has no bridge
  equivalent), and it fails as an exec-format error rather than a clean message.
- **Credential subset.** Environment statics and web identity, shared profiles (`role_arn` +
  `source_profile`/`credential_source`, `mfa_serial`, `credential_process`, SSO cache), ECS
  container credentials and IMDSv2 are supported. MFA-token AssumeRole reads the one-time code
  from the terminal (echo suppressed) or from an injected token provider; a non-interactive run
  with neither fails with a clear error.
- **Session lifetime.** Amazon's idle timeout and one-hour session cap still apply. A session that
  dies mid-command fails the task rather than re-running it, because the remote state is unknown.
- **The controller needs no AWS CLI and no session-manager-plugin** - the improvement over
  Ansible's plugin, which requires both plus a bucket.

### AWS SSM four-way comparison: console parity baseline (issue #1691)

The #1664 live four-way comparison (ansible/krikri over ssh/ssm, same playbook and role) found one
recap delta: `ansible-playbook` over SSH reported `ok=11` while the other three runs reported
`ok=12`. It was not a krikri counting defect.

- With the same gathering mode and capture (no TTY color), the exact play is **byte-identical**
  between ansible-core 2.21.6 and krikri over both local and SSH: 55 identical stdout lines, the
  same interpreter-discovery warning on stderr, `ok=12 changed=6`. `meta: flush_handlers` is not
  counted in `ok` by either engine; a notified handler is counted
  (`test/integration/meta_flush_handler_recap_test.cr` pins this).
- This box exports `ANSIBLE_GATHERING=smart` and
  `ANSIBLE_CACHE_PLUGIN=community.general.pickle` with
  `ANSIBLE_CACHE_PLUGIN_CONNECTION=/tmp/ansible_facts_cache`. Ansible skips the implicit
  `Gathering Facts` task on a host whose facts are still warm in that cache, even when the play
  says `gather_facts: true`. That is what produced the original one-`ok` delta: the final
  ansible/SSH run had a warm `ssh-target` entry while ansible/SSM's `ssm-target` was cold. (krikri
  now reads the same pickle cache too - issue #1838 - but a warm-vs-cold pair still explains a
  one-`ok` difference on its own.)
- Four-way runs must be normalized: clear/disable the fact cache (or set
  `ANSIBLE_CACHE_PLUGIN=memory` and `ANSIBLE_GATHERING=implicit`) and capture both engines without
  a TTY, or with `ANSIBLE_NOCOLOR=1`. With that, the two consoles match byte for byte for this
  play.
- Accepted transport-only tier-3 differences: Ansible's SSM plugin prints its own
  S3/bucket/session-manager-plugin notices (and requires both), while krikri prints one
  ignored-bucket warning and moves everything over the session; the Python
  interpreter-discovery warning appears where a Python interpreter is discovered (native facts
  over SSM discover none). Neither changes a task result or a recap counter.

### A non-string `import_tasks:` file value crashes real Ansible; imitated only for play-level tasks and handlers

A static import whose target is not a string, in the mapping form
(`import_tasks: {file: 46}`), makes real `ansible-playbook` (2.19.11 and 2.21.6) die at
playbook-load time with an uncaught Python `TypeError`: its own `DataLoader.path_dwim` runs
`len()` over the `_AnsibleTaggedInt` in `parsing/quoting.py`, so the run prints
`[ERROR]: Unexpected Exception, this is probably a bug: object of type '_AnsibleTaggedInt' has no len()`
followed by the two full Python tracebacks and exits 250 - before any play output. The free-form
form (`import_tasks: 5`) is caught by Ansible's own type check (`unexpected parameter type in
action: <class '..._AnsibleTaggedInt'>`). krikri counterfeits that whole crash byte for byte
against 2.21.6 (rc=250 included) when the import is a play's task, pre-task, post-task or
handler (`StaticImportNonStringFileError`, issue #1122): the frames are fixed for the release,
only the play.py entry differs between the tasks and handlers sections. Imports in the contexts
whose frames that render does not cover - a role's tasks, a block-nested import, a nested import
inside another statically imported file; each loads through different `helpers.py` frames - still
report the stringified value's missing-file error (`Unable to retrieve file contents. Could not
find or access '<dir>/46' ...`) at rc=1, i.e. they diverge the way the whole class did before
#1122. Issues #934, #945, #1122.

### Nested/non-string tag crash surfaces are not imitated (issue #3625)

ansible-core 2.21.6's `Taggable._load_tags` keeps list items native and passes them to
`_RESERVED.intersection(tags)`, so a nested list/dict item (`tags: [[a, b], c]` or
`tags: [{a: b}]`) dies at load with an uncaught Python `TypeError: unhashable type:
'_AnsibleTaggedList'`/`'_AnsibleTaggedDict'` and the full traceback (rc=250). Its
`--list-tasks`/`--list-tags` formatter then either sorts or joins the tag list with Python
`str` operations, so a non-string tag (`tags: [2]`, `[true]`, `[1.5]`, a date/datetime)
raises `TypeError: '<' not supported between instances of ...` or `sequence item 0: expected
str instance, ... found` (rc=250). krikri deliberately does not reproduce these Python crash
surfaces: nested tag lists keep being flattened and container items stringified, and listing
prints the native values cleanly (sorted by type, then value) instead of crashing. The real
behavioral gaps - scalar comma splitting, native-typed tag selection (`--tags 2` no longer
matches an int tag), and the runtime post-validation refusal of float/date/datetime tag items -
are matched byte for byte (divergence cases `3625-*`). Real's post-validation error chain
prints the effective tag list in Python `set` order, which is hash-randomized per process for
mixed types; krikri prints the loaded order, so a multi-tag repr is only guaranteed to match
when the tag list has a single distinct item order.

### Fact gathering does not need Python on the target

Real Ansible's `Gathering Facts` fails on a host with no `/usr/bin/env python3` (`The module
interpreter '/usr/bin/env python3' was not found`, recap `failed=1`). krikri's `setup` is a compiled
binary and needs no Python, so it gathers facts and the play proceeds. This is inherent to the
compiled-module design, not a defect; a role then failing later on that host (e.g. a variable only
defined from facts) is the same role-side gap either way.

### A task that deletes Ansible's own in-flight module payload fails only real Ansible; krikri runs it fine (issue #1795)

Real `ansible-playbook` stages every module's ansiballz payload under
`<remote_tmp>/ansible_ansible.legacy.<module>_payload_<rand>/` (default `remote_tmp` is `/tmp`) and
the module reads that zip lazily while it runs, so a task like
`softasap.sa-container-bootstrap`'s `CLEANUP | rm -rf /tmp/* /var/tmp/*` deletes the running
module's own payload mid-execution. Ansible's command module then dies (`FileNotFoundError` inside
`_ansiballz/_loader.py`), the task reports
`fatal: [testhost]: FAILED! => ... Module result deserialization failed: No start of json char found`
(surfacing as `...ignoring` under the role's ignore), and the recap shows `ignored=1` / `changed=56`
where krikri reports the task's real result (`changed`, `ignored=0` / `changed=57`). krikri's
modules are self-contained compiled binaries with nothing left in `/tmp` to delete, so the cleanup
just succeeds.

Deliberate: matching this would mean staging decoy payloads shaped like Ansible's under `/tmp` and
then failing, with a counterfeit Python traceback naming `command_payload_<rand>`, whenever a task
removes them; that is effort spent reproducing Ansible's own self-sabotage, not a semantic property
of `rm -rf /tmp/*` (Ansible's docs steer operators to `ANSIBLE_REMOTE_TEMP` for exactly this
hazard). Where a role rides on that failure (as here: only the recap counters and the
changed-vs-failed label of one ignored cleanup task change), krikri reports the sane result and the
run diverges; that divergence is accepted, not fixed. Round 29926405, logs___1795578916.

### The static-musl Linux release binary cannot reach a musl host's `crypt()`

`password_hash` resolves libxcrypt/libc's `crypt()`/`crypt_gensalt()` at runtime (`dlopen`), the way
ansible's own `CryptFacade` does, so a host with libxcrypt (any glibc distro) gets byte-identical
hashes, a host without it degrades with Ansible's own `crypt cannot be used as the 'libxcrypt'
library is not installed or is unusable.`, and a bare musl `crypt()` (no `crypt_gensalt`) gets
Ansible's hand-built salt string instead (live-verified in an Alpine container: the same
`$6$rounds=656000$mysalt$...` libxcrypt produces).

The exception is the *shipped* `krikri-*-linux-*.tar.gz` binary: it is fully static musl, and musl's
static `dlopen` is a stub that fails, so on an Alpine/musl host even the musl `crypt()` compiled into
that binary is unreachable and `password_hash` reports the libxcrypt-missing error where a
Python-based Ansible on the same host would succeed. Deliberate: the alternative is statically
vendoring libxcrypt into the release build (an extra source build per arch) to buy back one filter on
a distro the static binary exists to avoid depending on in the first place.

### No automatic cross-compilation of plugin binaries for a foreign-arch target

krikri's modules are compiled binaries uploaded to the target and exec'd there, so an x86_64
controller managing an aarch64 target (a Raspberry Pi) needs binaries built for aarch64 - real
Ansible ships Python modules and has no equivalent constraint. krikri probes every target's
architecture over its own SSH channel (`uname -m`, folded into the upload path's existing
listing round trip, remembered in the plugin-state cache as `_arch` so warm runs never re-probe)
and then:

- same arch as the controller: the default `plugins/` binaries, exactly as before (unchanged
  path, byte-for-byte);
- different arch, and a `plugins-<arch>/` directory exists next to the `krikri-playbook`
  executable (or `bin/plugins-<arch>/` in the checkout): those binaries are selected, compared
  by md5, and uploaded like any other - one fat-plugin binary per arch dir serves every module
  name, mirroring build.sh's hardlink model;
- different arch, no `plugins-<arch>/` build: the run fails immediately with
  `PluginArchUnsupportedError` naming the missing directory and the remedy, before any
  multi-MB upload of a binary the target's kernel would refuse with exec-format error. The
  host is NOT booked UNREACHABLE (it answered - the controller has nothing runnable for it);
  its first task fails with the same message and the host halts from there.

The deliberate limit: krikri does not cross-compile those binaries for you. Crystal has no
practical turnkey cross-build for this project's plugin set (each plugin links the Crystal
stdlib against target-arch libgc/libyaml/libpcre, so a proper cross toolchain plus per-arch
native libraries would be needed), so the supported flow is: run `./build.sh` on a machine of
the target's architecture (a Pi, an ARM cloud box, an emulated/chroot arm64 environment) and
copy the resulting `bin/plugins/` directory to the controller as
`<krikri-install-dir>/plugins-<arch>/`. Verified live (2026-10-11) against a real sshd target
reporting aarch64 (a `/usr/local/bin/uname` shim inside an ubuntu:22.04 podman container
standing in for the CPU, since this dev box has no qemu-user-static/binfmt registration and
registering binfmt_misc needs root): the per-arch build was selected, uploaded and executed on
the target (remote file md5-identical to `plugins-aarch64/command`, not the default binary),
and the no-build case failed with the actionable message. A genuine foreign-CPU exec was not
exercised - nothing on this machine can execute aarch64 code - but the exec surface itself is
the same code path the same-arch run has always used. Decided 2026-10-11.

### External module plugins (issue #1755): v1 limits

`--plugin-path DIR` (repeatable) and `KRIKRI_PLUGIN_PATH` load `module` (target-side) plugins
built outside this tree, in any language that produces an executable. The module boundary was
already a process boundary (JSON config on stdin, JSON result on stdout) and upload, md5
de-duplication, batching and remote staging are name-keyed, so an external plugin behaves like
a built-in one. The layout, resolution rules and the frozen `protocol: 1` config/result shape
live in `docs/external-plugins.md`. The deliberate v1 limits:

- **`module` plugins only.** Action, filter, test and lookup plugins, callbacks, Python plugins
  and installed collections, custom inventory/connection/strategy/vars/become plugins, plugin
  manifests/aliases and in-process shared-library loading are all out of scope.
- **Per-platform binaries are required, with no cross-build and no flat fallback.** A remote
  target whose platform key differs from the controller's resolves `plugins-<key>/<name>` ONLY;
  a miss fails early with `PluginArchUnsupportedError` naming the directories searched. The
  controller's own build, or a flat file in the same root, is deliberately never used for such
  a target - it could only die there with an exec-format error. Local connections (including
  `delegate_to: localhost`) and same-platform or not-yet-probed targets use the flat `<name>`
  only. Static linking is strongly recommended (musl/static for Linux, static Go/Crystal/Rust
  builds): the same executable is uploaded to every managed host, so a dynamically linked
  binary needs a matching libc/runtime there, and a shebang script needs its interpreter.
- **External plugins are daemon-ineligible.** The persistent ssh daemon and the local daemon
  both run a resident copy of the fat plugin binary whose dispatch table is compiled in, so an
  external name can never be served from one. Such a task takes the one-shot transport, and a
  batch group containing one is sent over the script transport instead of the daemon. Results
  are identical; only that group's daemon speedup is forfeited.
- **Names are flat path components.** `[A-Za-z0-9][A-Za-z0-9_.-]*`, no namespace
  `simple_plugin_name` strips (`ansible.*`, `community.general.*` and friends), no shadowing of
  a built-in module or of a name krikri only knows as an alias (`raw`, `systemd_service`, ...),
  no `plugins-` prefix, and one name provided by two roots is an error - the name is a path
  component locally, in the remote staging directory and in the shell/batch target string. A
  registered name does shadow a removed-module tombstone, the same way a role's own
  `library/<name>` source does, so an external plugin can replace a module ansible-core removed.
- **Plugin roots are a trust boundary.** A root must exist, be listable, not be a symlink, not
  be group- or world-writable, and be owned by the invoking user or root; plugin files must be
  regular (non-symlink) executables matched by exact filename, and `plugins-<key>/` directories
  must be real directories (the fat-plugin "any executable in the directory" fallback
  deliberately does not apply). `KRIKRI_PLUGIN_PATH` is the only injection
  route - a task's `environment:` never influences resolution - and it is inherited by krikri's
  own child processes, which is how the local `__async_run` re-invocation finds the same roots.
- **`--plugin-path` is krikri-only.** `library/`, `ANSIBLE_LIBRARY`/`[defaults] library` and
  `ANSIBLE_*_PLUGINS` keep meaning exactly what they mean to Ansible, and `krikri-lint` has no
  `--plugin-path` in v1 (it stays permissive for collections it has no captured tree for).

### Docker TCP-unreachable wording embeds a Python heap pointer

- A docker module run with `DOCKER_HOST` pointing at a closed TCP port fails with
  `Error connecting: Error while fetching server API version: HTTPConnectionPool(host='...',
  port=N): Max retries exceeded with url: /version (Caused by NewConnectionError('<urllib3.
  connection.HTTPConnection object at 0x7f...>: Failed to establish a new connection: [Errno 111]
  Connection refused'))` - the `object at 0x...` address is a live Python heap pointer, printed
  by real itself. Three runs of real ansible-playbook 2.19.11 against the same closed port
  produced three different addresses (`0x7f0a371d01a0`, `0x7f364e4d41a0`, `0x7fb1ca5c81a0`,
  2026-10-10), and krikri's own rendering (same wording, its `ex.object_id` in place of the
  Python address) varies the same way run to run - the wording, chain shape and errno match;
  only the per-process address differs on BOTH engines, so byte-for-byte comparison of this
  one field is meaningless. (krikri's errno is recovered through a blocking connect re-probe,
  0.9.1611: Crystal's own non-blocking connect surfaces EINPROGRESS without ever reading
  SO_ERROR, so the caught errno was never the verdict real's blocking socket reports.)
  Every other docker failure surface (SDK and CLI) is verified -
  see issue #6. Decided 2026-10-10.
- The same pointer is in the other transport branch too: an unresolvable `docker_host` never
  reaches a socket, so urllib3 reports `NameResolutionError("<urllib3.connection.HTTPConnection
  object at 0x...>: Failed to resolve '<host>' ([Errno -N] ...)")` and quotes that same live
  address. The kpg round's `docker_volume` task (issue #2138, `000001-multi-docker_image-chaos`,
  check mode, scheme-less `docker_host: pbssuu`) diverged on nothing else: real printed
  `0x7f05553d5910` and krikri `0x727ebd4ead70`, while the pool spelling, the `port=2376`
  default, the `[Errno -3] Temporary failure in name resolution` code, the origin block, the
  fatal JSON and the recap (`ok=20 changed=0 ... ignored=4`) matched byte for byte. Two runs of
  real ansible-playbook 2.21.6 on one host produced `0x7f1b122730e0` and `0x7f26d5f330e0`
  (2026-12-01), so no engine can ever agree on that field and the generator has no
  `object at 0x<hex>` mask. What krikri owns - the 12-hex-digit address it substitutes for
  Python's, so the mask can be written against a fixed-width shape - is pinned by
  `test/unit/docker_connect_error_test.cr`.

### mysql shard's `VerifyCA` mode also verifies the hostname

The mysql/pg helpers pass each module's real TLS parameters through
(`client_cert`/`client_key`/`ca_cert`/`check_hostname` for mysql,
`ssl_mode`/`ca_cert`/`ssl_cert`/`ssl_key` for postgresql). One
verification detail remains a vendored driver's limit:

- The mysql shard's `VerifyCA` mode also verifies the hostname, because
  Crystal's `OpenSSL::SSL::Socket::Client(hostname:)` always installs an
  X509 host check when verification is on. So `ca_cert` + `check_hostname:
  false` (PyMySQL: chain-only) is stricter here than in real Ansible.

This requires a driver change (a fork release for mysql). Decided
2026-11-11: wire what the drivers support, do not silently pretend to
verify.

### mysql `connect_timeout` bounds only the TCP connect, never the handshake read (issue #1961)

The mysql shard (our fork, `crystal-ansible-0.9.344`) takes a
`connect_timeout=N` URI param that bounds the TCP connect and nothing else.
That is deliberately PyMySQL's shape, live-verified against ansible-core
2.21.6 + ansible.mysql 5.2.0 + PyMySQL 2.2.8: PyMySQL passes
`connect_timeout` only to `socket.create_connection` and then resets the
socket timeout to `read_timeout` (None by default), so real Ansible also
blocks forever on a peer that accepts and never sends the server greeting
(strace showed its module parked in a bare blocking `recvfrom`). Making
krikri time out there would be a divergence in the other direction, so the
silent-peer hang stays as-is. Two smaller gaps ride along, both accepted:

- The AF_UNIX connect is not bounded (PyMySQL wraps the unix connect in the
  same timeout). Reaching it needs a unix listener with an exhausted accept
  backlog, which no corpus case can pin; a stale socket file fails with
  ECONNREFUSED instantly either way.
- On a timed-out connect, the MySQLdb (libmariadb) connector's failure
  wording is unverified, so that branch keeps the errno probe (and its
  empty tail when the probe learns nothing) - and the same is true of its
  handshake-read behavior, which was never checked; only the PyMySQL path
  was live-verified. The PyMySQL wording -
  `(2003, "Can't connect to MySQL server on '<host>' (timed out)")` - is
  live-verified and pinned by the `1961-mysql-connect-timeout` corpus case.

A connect_timeout OUTSIDE `(0, 31536000]` is not dropped silently either:
PyMySQL's own `__init__` range check rejects it with
`connect_timeout should be >0 and <=31536000` before any socket exists
(live-verified for 0 and -5, same corpus case), and the plugins short-
circuit with that text. A NON-INTEGER connect_timeout on mysql_db/mysql_user
(the two plugins that carry no argument validation, so no type failure)
still reaches neither: it is dropped by the URI builder and the connect runs
unbounded - tracked as #1975 (the two plugins' missing argument
validation), alongside the dump/import connect gap in #1976.

### `password_mechanism=sshpass` is not implemented (askpass is always the fallback)

ansible-core 2.21.6 defaults `password_mechanism` to `ssh_askpass` and only needs the `sshpass` program when
the option is set to `sshpass` explicitly (without it installed, real fails the host with `to use the
password_mechanism=sshpass, you must install the sshpass program`). krikri has no such option: with a
connection password it uses `sshpass -e` when the program exists and otherwise OpenSSH's `SSH_ASKPASS`
(helper in a fresh 0700 directory, password via `SSHPASS` in the environment only), so a play that sets
`ansible_ssh_password_mechanism: sshpass` without `sshpass` installed succeeds here where real fails.
Decided 2026-10-08: lenient direction, not worth emulating.

### Callback-plugin emulation covers exactly two shapes; everything else is skipped with a warning

There is no generic callback-plugin architecture. `ANSIBLE_CALLBACKS_ENABLED` implements exactly
the spellings ansible-core 2.21 resolves to `ansible.posix.profile_tasks` - the FQCN, the legacy
short form `profile_tasks`, and the `ansible.builtin.`/`ansible.legacy.` prefixed forms - and only
when a loader path really carries that plugin (the ansible.posix collection, or a local legacy
`profile_tasks.py`). Without it real cannot load the callback at all, so it prints its skip warning
and there is no timing display to emulate (issue #2829);
`ANSIBLE_STDOUT_CALLBACK` recognizes exactly `oneline` (plus a no-op `default`, which is what
krikri's hardcoded display already is) and every other value there is a hard startup error. Every
other `ANSIBLE_CALLBACKS_ENABLED` entry is warn-and-skipped instead, like upstream: a name no
loader path (the playbook's and roles' `callback_plugins/`, `ANSIBLE_CALLBACK_PLUGINS`, the
configured roots, a collection's `plugins/callback/`) provides gets Ansible's own
`[WARNING]: Skipping callback plugin 'X', unable to load`, and a callback ansible would load gets
krikri's own `[WARNING]: Callback plugin 'X' cannot be executed by krikri-playbook and is ignored.`
Neither aborts the run (issue #1473: a reporting plugin must not stop the play). Custom callback
plugins are therefore never EXECUTED, so their own output lines (and any behavior they add, e.g. a
custom stdout callback named via `ANSIBLE_STDOUT_CALLBACK`) are missing from the run. Listing modes
(`--syntax-check`/`--list-*`) print no callback warning, matching upstream. Consequences:

- `profile_tasks` is matched by NAME (`krikri-playbook.cr`'s callbacks-enabled loop) without first
  checking that its source resolves, unlike the warn-and-skip path above, which asks
  `CallbackPluginLoader.find_source`. On a controller without ansible.posix installed, real prints
  `[WARNING]: Skipping callback plugin 'ansible.posix.profile_tasks', unable to load` and produces
  no timing blocks, while krikri enables the emulation and prints them. Tracked as issue #2829.
- `profile_tasks`' own config surface is not implemented: `PROFILE_TASKS_TASK_OUTPUT_LIMIT` stays
  at the default 20 rows, `PROFILE_TASKS_SORT_ORDER` stays at the default descending, and
  `PROFILE_TASKS_SUMMARY_ONLY` is not honored. The -vv+ per-row `task path:` line under each recap
  row is not rendered either.
- Other aggregate callbacks (`profile_roles`, `profile_json`, `community.general.*` timings) and
  custom aggregate callbacks are skipped with a warning rather than run, so the lines they would
  print are absent.
- Other stdout callbacks (`minimal`, `dense`, `json`, `-t/--tree`) are not implemented and error.
- `ANSIBLE_CALLBACK_WHITELIST` (removed upstream >= 2.12) is deliberately NOT read.

On the oneline side, two scope bounds: -v/-vv/-vvv output is not reshaped by the callback beyond
suppressing the default callback's own artifacts (task banners, `task path:`, NOTIFIED HANDLER
lines) - controller-side verbose output is unchanged - and a task-level error's [ERROR] chain
block collapses to oneline's own `An exception occurred ...` line plus the FAILED! dump, as the
real callback's exception branch does. Also accepted: looped `include_tasks:`/`include_role:`
iterations print one line per iteration under oneline where real prints the whole loop as a
single aggregate (the per-iteration results never reach this engine as one aggregate shape).
Decided 2026-10-10.


### Third-party strategy plugins are refused at startup

`strategy:` resolves `linear`/`free`/`host_pinned`/`debug`, and for any other name looks for a
`<name>.py` on Ansible's strategy loader paths: the playbook-adjacent `strategy_plugins/` first, then
`ANSIBLE_STRATEGY_PLUGINS` (replacing the defaults) or the configured `plugins/strategy/` roots.
Real loads and runs such a plugin: Ansible's loader deprecates a non-`ansible.builtin` strategy with
two stderr lines, then `StrategyModule#run` drives Ansible's whole iterator. That is Python
control-plane code this engine has no seam for, so a play naming a plugin found on those paths stops
at startup with `[ERROR]: Strategy plugin '<name>' (<path>) cannot be executed by
krikri-playbook; ...` and rc 1. Warning and running as linear instead (krikri's behavior for issues
#1439/#1456) let a play finish with results the plugin never produced - a retry plugin turns a
first-attempt failure into a passing third attempt, so `failed=1` against real's `ok=1` (issue
#1657). A name on none of those paths still fails with Ansible's own `[ERROR]: Invalid play
strategy specified: <name>` (rc 1); a fully qualified collection strategy name
(`namespace.collection.name`) is not resolved and errors the same way. `debug` is Ansible's linear
strategy plus an interactive stdin prompt on a failed task: the linear half runs, the prompt does
not. Decided 2026-11-20.

The retry fallback (issue #1542) is the explicit opt-in to a degraded linear run: with
`KRIKRI_STRATEGY_RETRIES=<n>` (and `KRIKRI_STRATEGY_RETRY_DELAY=<seconds>`, default 5) set, a play
whose strategy plugin was found runs as linear instead of being refused, with Ansible's own
deprecation pair (no line of krikri's own, so the transcript stays comparable to real's) and every
task that wrote neither `until:` nor `retries:` retried on failure the way ansible's task_executor
does once `retries` is set (its condition defaults to `not utr.failed`) - reproducing the plugin's
pass/fail outcome (`ok=1` with the counter at the attempt count instead of a first-attempt
`failed=1`; see the `1657-strategy-plugin-retry-fallback` corpus case). The env var is the
operator's acknowledgement that the plugin's own code is not running. The settings are read ONLY for
such a play, so an inherited environment never reshapes a run krikri does implement, and an
unparseable value stops the run. The portable migration for anything else a plugin does -
logging/decorating the linear run, altering worker affinity, ordering beyond linear - is to move
that behavior onto the tasks. Decided 2026-11-20.


### Vars plugins: legacy `.py` plugins run, collection plugins do not

krikri executes a legacy `VarsModule` (a `.py` file under the playbook-adjacent
`vars_plugins/`, `$ANSIBLE_HOME/plugins/vars`, `/usr/share/ansible/plugins/vars` or the
dirs named by `ANSIBLE_VARS_PLUGINS`) by importing it into a controller-side python
process that has ansible-core available, the way `ansible-playbook` does (issue #1474).
That includes the constructed plugin's own `use_vars_plugins: true` pass, where real
re-runs the configured vars plugins while it builds the variables its
compose/groups/keyed_groups expressions read (issue #2822); only a plugin whose own
`stage` option admits `all` takes part there, exactly like real's `_plugin_should_run`.

A vars plugin that lives inside a collection
(`collections/ansible_collections/<ns>/<col>/plugins/vars/<name>.py`, enabled by its
FQCN in `[defaults] vars_plugins_enabled`) is NOT executed. Two pieces of ansible's
machinery are missing for that, and both apply to every vars pass, not just the
constructed one: the controller wrapper imports plugin files by path and never resolves
an FQCN through the collection loader, and it registers the plugin under a synthetic
module name, so a collection plugin's `ansible_collections.*` or relative imports would
not resolve either. Reading the FQCN list is easy; making a collection plugin import
the way ansible imports it is a collection-loader seam this engine does not have, and
the task-stage vars pass has the same gap. So a collection vars plugin contributes
nothing: a host var or a constructed `compose:` expression that reads it is undefined.
Confirmed against 2.21.6 with an `ns.col.colvars` plugin (see the
`2822-constructed-custom-vars-plugins` corpus NOTES). Decided 2026-12-14.


### `ansible.cfg` is read for sixteen keys; every other setting is env-var or play-var only

- krikri locates `ansible.cfg` the way Ansible does (`$ANSIBLE_CONFIG`, `./ansible.cfg`,
  `~/.ansible.cfg`, `/etc/ansible/ansible.cfg`) and reads sixteen keys, the ones whose absence
  changes a run's outcome or output rather than its decoration: `[defaults] inventory`,
  `roles_path`, `library`, `collections_path`, `callback_plugins`, `callbacks_enabled`,
  `stdout_callback`, `remote_user`, `deprecation_warnings`, `forks`, `host_key_checking`,
  `poll_interval` and `show_custom_stats`, `[ssh_connection] ssh_args` and `host_key_checking`, and
  `[inventory] enable_plugins`. Each also has its env form (`ANSIBLE_INVENTORY`,
  `ANSIBLE_ROLES_PATH`, `ANSIBLE_LIBRARY`, `ANSIBLE_COLLECTIONS_PATH`,
  `ANSIBLE_CALLBACK_PLUGINS`, `ANSIBLE_CALLBACKS_ENABLED`, `ANSIBLE_STDOUT_CALLBACK`,
  `ANSIBLE_REMOTE_USER`, `ANSIBLE_DEPRECATION_WARNINGS`, `ANSIBLE_FORKS`,
  `ANSIBLE_HOST_KEY_CHECKING`/`ANSIBLE_SSH_HOST_KEY_CHECKING`, `ANSIBLE_POLL_INTERVAL`,
  `ANSIBLE_SHOW_CUSTOM_STATS`, `ANSIBLE_SSH_ARGS`, `ANSIBLE_INVENTORY_ENABLED`), which outranks the file. Env var > ini >
  default, and a relative ini path resolves against the config file's own directory, as Ansible's
  `ConfigManager` does.
- `deprecation_warnings` is the one read for its decoration: it is the switch ansible's own
  "Deprecation warnings can be disabled by setting `deprecation_warnings=False` in ansible.cfg"
  hint names, so leaving it unread meant a project could not silence that output at all
  (issue #1660). It suppresses deprecation blocks and the hint, never a `[WARNING]`, and the
  result's `deprecations` list is untouched.
- `show_custom_stats` is the one read for output a project explicitly turns ON: it is the switch
  behind real's `CUSTOM STATS:` block (set_stats' output, issue #2604), and unread, a project could
  never see that block without also setting the env var.
- Every OTHER ini key is still ignored. Seen in practice: `[defaults] inject_invocation = True`
  (2.21's default is off; real then echoes `invocation`, krikri does not - the #909/#910 repro
  shape), the `fact_caching*` keys (the cache reader is env-only, `src/krikri/fact_cache.cr`),
  `[defaults] gathering`, and the `profile_tasks` knobs.
- The same switches do work through their environment variable (`ANSIBLE_INJECT_INVOCATION`,
  `ANSIBLE_CACHE_PLUGIN`, `ANSIBLE_GATHERING`, ...) or a play var where Ansible has one
  (`ansible_inject_invocation`); those are what krikri reads where the ini tier is unsupported.
- No general INI parser is planned: the file's key/merge semantics are a large surface for settings
  that mostly have an env-var equivalent. The sixteen above were added because dropping them made a
  playbook target the wrong inventory, lose its roles/modules or open ssh as the wrong user
  (issue #1478), printed output a project had explicitly turned off (issue #1660), searched
  collection roots ansible does not (issue #2010), accepted an unknown host key a project refused
  (issue #1682), polled async tasks on a different cadence (issue #2196), or omitted the custom-stats
  block a project had explicitly turned on (issue #2604).
  Decided 2026-11-07, amended 2026-11-17, 2026-11-20, 2026-11-28, 2026-12-14 and 2026-12-23.


### One playbook file per invocation

`krikri-playbook` runs exactly one playbook file per invocation and rejects a second positional
file ("Error: Please specify exactly one playbook file"). `ansible-playbook` accepts several
playbook files and runs their plays in order as one run: one inventory, one recap, one exit code.
Not implemented - run the playbooks one at a time, or merge their plays into one file.


### Output-parity tiers: the cosmetic warning tier is best-effort, not a divergence to fix

Byte-for-byte parity with `ansible-playbook` 2.21.6 is the bar for everything a user or a script
can act on (tiers 1-2 below), and only best-effort for cosmetic warning text (tier 3):

- **Tier 1 - behaviour:** exit code, per-task results (`ok`/`changed`/`failed`/`skipped`), the
  `PLAY RECAP` counters, and the host's resulting state. Every difference is a defect.
- **Tier 2 - structured output:** module result fields, JSON shape and key order, `no_log`
  censoring, fatal error wording, and the `Origin:` error context under task errors. A difference
  is a real gap and gets an issue: this is the output tools and log scrapers consume, and `no_log`
  censoring is security-relevant.
- **Tier 3 - cosmetic warnings:** `[WARNING]`/`[DEPRECATION WARNING]` block text, their order and
  dedup, and Python-internal notices krikri counterfeits (`INJECT_FACTS_AS_VARS`,
  `to_text`-import deprecations). Fixed opportunistically when cheap, never a blocking divergence
  issue: ansible-core's own warning text changes between releases (2.23/2.24 already remove some),
  so chasing it is a moving target. Tier-3 noise that actually confuses users can still earn a fix.

The divergence-corpus tests stay exact in all tiers for what krikri already matches: the tiering
decides which NEW findings are issues, not what the tests assert. Differences unmatchable by
nature (PID, timestamp, Python string-hash randomization) are a separate list, below. Decided
2026-11-18 (trialled: revisit with evidence, not by relitigating).

### Console-output differences from ansible-core 2.21.6 that cannot be matched

krikri aims for byte-for-byte identical stdout/stderr/exit code to `ansible-playbook`
2.21.6 (checked with `scripts/output_parity.sh` and the per-module
`krikri-playbook-generator`). The known exceptions:

- Random per real run: temp file/dir names, string-set order (`union`/`intersect`/... on lists of
  strings) when no `PYTHONHASHSEED` is pinned, and the order of several invalid options in one
  error message. Integer set order *is* reproduced, and so is string set order under
  `PYTHONHASHSEED=0` - the zeroed hash secret rounds run under (src/krikri/py_set.cr); any other
  seed randomizes CPython's secret per process, which no output can match.
- Loops over `difference` / `symmetric_difference` of lists of strings (e.g.
  `loop: "{{ a | difference(b) }}"`, seen in l3d.sshd tasks/keys.yml): ansible-core builds these
  with `list(set(a) - set(b))`, so the item order comes from Python set iteration under
  per-process string-hash randomization and differs between real runs unless `PYTHONHASHSEED`
  pins it; krikri reproduces CPython's order under `PYTHONHASHSEED=0` and otherwise emits its own
  fixed order, which cannot match a random one. Integer lists are always reproduced
  (src/krikri/py_set.cr). Issue #355.
- `community.general.filesystem`'s `value of fstype must be one of: ...` is built by real from a
  Python set of strings, so **Python string-hash randomization** reorders it per process -
  unmatchable by design; the generator masks it (`FSTYPE-SET-ORDER` in masks.cr).
- `ansible.posix.firewalld_info`'s `Please note: zone:(...) have been ignored in the gathering
  process.` note, and the `collected_zones` / `undefined_zones` lists beside it, come from
  `list(set(specified_zones) - set(collected_zones))` / `list(set(specified_zones) & set(all_zones))`
  (firewalld_info.py), i.e. **CPython's set-table order**. Under `PYTHONHASHSEED=0` - what the
  benchmark rounds export for both engines - that order is stable, and krikri reproduces it exactly
  (its probe IS CPython with the same seed): issue #2621's corpus case
  (`test/fixtures/divergence/2621-firewalld-info-zone-gather`) replays the kpg round's own
  `zone:(gwzylc,kotoaj,mvlofi)` / `zone:(sujcww,lnzequ)` verbatim. With a RANDOM secret (no
  `PYTHONHASHSEED`) two real runs disagree with each other - issue #1628's five runs in one
  container alternated between `zone:(wmnfiv,lecefn)` and `zone:(lecefn,wmnfiv)` - so krikri keeps
  the declared order (deduped, one of real's possible orders; sorting would match no better), which
  cannot match a random one. Only that unpinned case is a deliberate limit, and the kpg generator,
  which does not export the seed, is where it shows up today (maskable there like
  `FSTYPE-SET-ORDER`); the role-tester rounds pin the seed and are matched.
- `unarchive`'s "Failed to find handler for ..." message joins the per-handler failure reasons
  (`Command ... could not handle archive`, `Unable to find required ... binary`) from a Python set
  of strings, so **string-hash randomization** reorders them per process (every sample differs,
  even cold vs warm of one round) - unmatchable by design under a random seed; under
  `PYTHONHASHSEED=0` (the seed benchmark rounds export) krikri reproduces CPython's order via
  `PySet`, and otherwise emits a fixed order (issue #255, earlier #112).
- A `uri:` result carries the server's HTTP `Date` response header as `date` (uri.py merges every
  response header into the result, `-` to `_` lowercased): the value is the server's per-request
  wall-clock stamp. Two real Ansible runs of one playbook print different values, and even a single
  run's five requests can straddle two seconds, so no two runs agree by construction (kpg issue
  #1073's whole masked diff was this value and nothing else). Unmatchable by design; only the value
  is masked, in `scripts/output_parity.sh` and `krikri-role-tester`'s `Compare` (`http-date`). The
  generator has no mask for it yet, so `krikri-playbook-generator` still reports the shape as a
  divergence.
- A `copy:`/`template:` `validate:` command's stderr is echoed raw, and a validator like `haproxy`
  prefixes every ALERT line with the PID of the process that parsed the config
  (`[ALERT]    (590) : parsing [...]`). That PID is assigned by the kernel to whichever validator
  process each engine spawns, so it differs between any two executions of the SAME engine: two real
  Ansible runs of one `validate:` task printed `(4175548)` and `(4182901)`, and issue #1090's whole
  emmetog.haproxy diff was that number and nothing else. Unmatchable by design; only the digits are
  masked, in `scripts/output_parity.sh` (the krikri-role-tester side needs its own
  `Compare::MASKS` entry, which the mask pass adds).
- `-vvv` module-execution mechanics lines (`ESTABLISH LOCAL CONNECTION ...`, `EXEC`/`PUT`,
  `Using module file ...`, `Pipelining is enabled.`): no interpreter, module file or staged tmp dir
  exists here, and those lines embed per-run random `ansible-tmp-<epoch>-<pid>-<random>` paths. Masked
  in `scripts/output_parity.sh`.
- `copy:`/`template:` at `-vvv` carry Ansible's `invocation.module_args` block naming its random staged
  Python module file; krikri emits none (the deterministic check-mode content-copy shape IS
  reproduced). Masked in `scripts/output_parity.sh`.
- Malformed `-e '{...'` JSON: Ansible prints a multi-part stderr chain and exits 4; krikri prints one
  line and exits 1.
- `--version`: Ansible's block names Ansible's version, config file and Python paths - facts a non-Python
  engine cannot truthfully reproduce.
- `--help`/unknown option: Ansible's listing comes from its own option set (including options krikri
  lacks) and an unknown option is argparse's `usage: ...` + `error: unrecognized arguments: ...` with
  exit 2; krikri prints its own usage, exit 1. Matching it would mean embedding Ansible's help text.
- Multi-host task-line ordering: Ansible's order for 2+ hosts comes from hash-randomized set iteration
  and fork scheduling (two Ansible runs already disagree byte-for-byte); krikri uses inventory/pattern
  order, so `scripts/cli_output_parity.sh` runs its execution cases against single-host play
  patterns and sorts the `hosts (N):` block in `--list-hosts`.
- Quote-soup task arguments (single-quoted Jinja with embedded escaped quotes as YAML quote soup):
  krikri's YAML/arg split keeps backslashes verbatim where Ansible's splitter unescapes them, so both
  "succeed" with different bytes; clean quoting is identical.
- Broken `with_*` loop source (`with_subelements:` missing its subkey term): Ansible fails with the
  lookup-plugin error plus a bare `Origin: <unknown>` / `invoke_lookup()` block; krikri degrades the
  loop to a failed task with the finalization chain. (The with_dict-on-None shape left this class in
  round 5410000: it now fails with the dict lookup's own refusal wording, byte-identical.)
- `template:` with `output_encoding:` as a YAML list of plain strings (`[a, b]`) reports Ansible's
  `unknown encoding: a,b` instead of the Python type error: the params wire comma-joins such a list,
  making it indistinguishable from STRING `"a,b"`, which real itself reads as a codec name.
- `include_role`/`import_role` with SEVERAL of `defaults_from`/`handlers_from`/`tasks_from`/
  `vars_from` wrong-typed: real picks which to report by Python set order (the same playbook
  alternates), so krikri cannot match it. Masked in `scripts/output_parity.sh` and the generator;
  message text and type still have to match.
- String-list or dict literal where Ansible's module crashes on the type, on a param the wire flattens:
  `debconf` with a plain-string-list or dict `value:`, and the Python `repr` of an all-string list in
  `copy`'s `remote_src` missing-source message. Only non-string scalars and lists with a non-string
  member are reproduced.
- Python-set iteration order in results: `openssl_csr`/`openssl_certificate` `public_key_fingerprints`
  and `postgresql_privs`'s multi-privilege list come from a Python set/frozenset in real
  (nondeterministic across Ansible runs themselves); krikri keeps the declared order. Other
  `ansible-core` releases may differ; 2.21.6 is the reference.
- `apt:`/`apt_repository:` update-cache retry warnings against a repo with no Release file
  (`webbylab.nginx-proxy`, #220): real's python-apt exception text includes a libapt-only
  `W:Repositories should provide a clear-signed InRelease file...` line the apt CLI never prints, and
  which attempt quotes which lines varies run to run on the same host (two real runs disagreed on
  attempts 1 and 4). The `Sleeping for N seconds` values are random jitter in both engines. Krikri
  reproduces the failure, retry count and final classification but not these bytes.

### Differential-fuzz residual leniency between the two Jinja evaluators

- What remains after triaging `bin/differential_fuzz` is deliberate, not defect: two-raw-string and
  numeric-string-vs-number orderings, per-filter argument type leniency (`| sum`/`| abs` on strings,
  `| split(dict)`, a bool-typed `split` separator expression), `not (...)` around an unimplemented inner construct,
  bare-callable attributes (`str.count`), and the lenient chain off a lenient undefined for bracket
  indexing (`missing_var[9]` stays the "undefined" sentinel - the load-bearing shape behind
  `x | default(other.thing.y)`). These live as tight predicates in
  `src/krikri/differential_fuzz/runner.cr` (`KNOWN_DIFFERENCES`); the fixed-seed CI slice is
  `test/unit/differential_fuzz_test.cr`, which runs in the normal suite. The exploratory sweep
  binary is dev-only and opt-in: no shipped binary links it, so `./build.sh` skips it unless you
  pass `--differential-fuzz`.

### Unsafe-data taint is a provenance-closed registry, not an AnsibleUnsafe type

- Real marks host-controlled strings with a type (`AnsibleUnsafeText`) that survives every
  operation; krikri registers the hostile TEXTS in a global registry closed under derivation -
  once a render decision establishes (by resolved name, expression provenance or substring
  containment) that an output was fed by execution data, the transformed output is registered too,
  so every later re-render refuses it by text. Same verdict as the type for every shape tested,
  but structurally approximate: a NEW re-render path must extend the hostile matrix in
  `test/integration/unsafe_data_test.cr`, not be assumed safe.

### `fetch:` refuses a destination that escapes `dest`, stricter than Ansible

- A `src` whose `..` components carry the composed `dest/<host>/<src>` path outside `dest`
  fails with "Detected directory traversal, expected to be contained in ..." instead of writing
  there. Ansible 2.21.6 writes through: its CVE-2019-3828 traversal guard never fires in this case
  (observed behavior, re-verified 2026-11-07). Deliberate: `src` can come from host-controlled data (e.g. `find:` results) and a
  controller-side write outside `dest` is exactly that CVE. Non-escaping paths match real
  byte-for-byte.

### Modules do not log "Invoked with" lines to the target's syslog/journal

- Every real Ansible module run writes `ansible-<module> Invoked with ...` to the target's
  syslog or journal (observed: 181 such lines in a local `/var/log/syslog` after a few playbook
  runs). Krikri's plugins write nothing there. A role that archives `/var/log`
  (`deekayen.log_mailer`'s `community.general.archive` + `fetch`) therefore sees a changed
  archive between a cold and a warm run under Ansible (syslog mtime/size moved) but an identical
  one under krikri, so `Archive logs.`/`Fetch logs.` read `changed` vs `ok` on the warm run.
  Deliberate: emulating the log lines would mean every one of the ~148 plugins writing
  Ansible-format entries to a host-specific log sink, for no behavior a playbook should depend on.
  The archive plugin's own comparison (member-header set, mtime-sensitive) matches real.

### `ansible_version` is pinned to a fixed ansible-core release, not this project's own version

- `ANSIBLE_VERSION_MAGIC_VAR` reports `2.21.6` regardless of which `ansible-playbook` is
  installed on the machine running krikri. Deliberate: version-gated role features expect a
  2.x-shaped comparison target, and this project's sub-1.0 version would make every such min-version
  check fail unconditionally. It will not drift to match whatever is locally installed.

### krikri's name resolution never consults an installed ansible-core or collections tree

- Decided 2026-11-18. krikri has **no runtime dependency on an Ansible installation** for reference
  data, and its decisions are identical whether or not ansible-core/collections are present on the
  controller. Module-name resolution (the builtin name/redirect tables, each captured collection's
  plugin file tree), the pinned per-module collection release, the action-plugin inventory and the
  `ansible.module_utils` deprecation events all come from krikri's own baked tables
  (`src/krikri/builtin_module_names_data.cr`, `src/krikri/collection_runtime_data.cr`, generated by
  `scripts/gen_builtin_runtime_data.py` and `scripts/gen_collection_runtime_data.py`). No
  name-resolution, version or deprecation answer reads an installed ansible-core or
  `ansible_collections` tree.
- The one scan of installed `ansible_collections` trees is for python plugin EXECUTION, not
  reference data:
  `CollectionIndex.roots` (`src/krikri/collection_index.cr:156`) adds an `ansible_collections`
  subtree found under `/usr/lib/python3*`, `/usr/local/lib/python3*`, `/opt`,
  `~/.local/lib/python3*/site-packages` and the configured collection paths, so an executed
  module's/plugin's `from ansible_collections.ns.coll...` and `ansible.module_utils` imports
  resolve (see `PythonModuleRunner#collection_search_roots`). Executing python plugins is NOT
  reference data and still reads the environment: a role's/playbook's `library/*.py` module, a
  collection's python plugin, and the `ansible.module_utils` imports those executed modules resolve
  all run through the target's `python3`.
- The same rule cuts the other way for names that exist ONLY in an installed collection. Role
  lookup searches the playbook-adjacent `collections/` tree plus `collections_paths`, and module
  lookup additionally reads the playbook-adjacent collection tree, so an installed tree real's
  `COLLECTIONS_SCAN_SYS_PATH` finds (a pip or user site-packages collection) is not a name source
  here: real resolves the role/module, krikri reports role-not-found or an unresolvable module.
  Live case tracked as issue #2831.
- Consequences, all accepted:
  - **A load-time refusal needs a decidable miss.** Real refuses a whole playbook at load (rc=4,
    zero tasks) for a module name it cannot resolve on the controller it runs on. krikri refuses
    the same way wherever its own tables prove the miss (issue #2895): a BARE spelling
    ansible-core's runtime data redirects into a collection whose captured release ships no such
    module, or into a collection the capture never saw AT ALL (issues #1986, #2476); an FQCN under
    a collection no capture ever saw, an FQCR whose subdir package is absent, or a name the pinned
    release was probed and found absent (issues #1909, #2246, #2497); an `ansible.builtin.`/
    `ansible.legacy.` leaf ansible-core ships neither as a module, an action plugin, nor a redirect
    for; and any bare name ansible-core's builtin/runtime redirect tables, the task's or role's
    `collections:` scope, and the role/playbook `library/` sources do not resolve (unscoped
    collections are never searched, issue #3131). The refusal carries real's
    own `[ERROR]` line and Origin block, and the escapes real's loader has stay: a role's or
    playbook's own `library/` source, an external module plugin, and the playbook-adjacent
    `collections/` tree. A legacy `action:`/`local_action:` directive stays lazy (real resolves
    that shape per host at run time, issues #666, #2836), as does a redirect target the capture DID
    record with routing/version data only (issue #1744). Any other unresolvable name takes the
    executor's unavailable-module flow instead: a `when:`-gated task skips cleanly and a genuinely
    reached one is reported with a `uses unimplemented plugin` line and the run exits 4 at the end
    (except under `--check` for the unported modules real itself skips there - the ones whose
    Ansible module declares `supports_check_mode=False`: real does no work either, so krikri
    reports nothing and keeps real's exit 0, issues #1647 and #1744; that covers every mutating
    google.cloud `gcp_*` module, whose generator never opts in, while the collection's `_info`
    readers do and keep the report). So a name that resolves only through a collection installed on
    the controller and absent from the capture still diverges - the controller-version limit the
    unknown-namespace FQCN refusal already accepts (issue #1909) - and the
    `ansible.mariadb.mariadb_db`-style aliases stay unconditional (real resolves those only where
    the collection is installed, issue #499).
  - **Version-gated behavior uses the pinned snapshot, not the controller's collections.** The
    plugin wire's `collection_version` and the 2.1.x-vs-2.2.x deprecation gate follow the captured
    release (ansible.posix 2.2.2, community.docker 5.2.1, amazon.aws 11.5.1, containers.podman
    1.17.0, ...), except when the play ships a playbook-adjacent
    `collections/ansible_collections/<ns>/<coll>` tree: its MANIFEST.json release wins, matching
    real's loader precedence for that play input. A controller whose release differs gets the
    pinned line's behavior: e.g. real against an ansible.posix 2.1.x tree prints the mount import
    deprecations, while krikri keeps the captured 2.2.2 release's silent behavior. Same class as
    the argument-spec snapshot limitation below; the collections installed on the machine no
    longer smooth it over.
  - **Counterfeited Python traceback frames use the captured install path.** They are spelled from
    this interpreter's `sysconfig` purelib plus `AnsibleInstall::CAPTURED_PACKAGE`, never from a
    discovered `ansible` package directory, so a virtualenv or distro install path no longer shows
    up in krikri's tracebacks (it shows the pip-default path instead).
  - `module_defaults: group/<name>` expands from the captured collections' `action_groups`; a group
    only an uncaptured collection defines no longer resolves.
- Regenerating: both generators are dev-time tooling and MAY read the capture environment; run
  `--check` after a target ansible-core/collection bump (CI does).

#### Collections on the controller's python `sys.path` are not searched (issue #2831)

- Decided 2026-12-14. Real's collection finder searches, in order, the playbook-adjacent
  `collections/` dir, the configured COLLECTIONS_PATHS, and every python `sys.path` entry that
  carries an `ansible_collections/` tree (`_AnsibleCollectionFinder.__init__` with
  `scan_sys_paths=True`). That last group is ambient controller install state: `pip install ansible`
  (or `--user`) lands the whole bundle in `site-packages/ansible_collections`, and PYTHONPATH
  points at any other install. krikri does **not** search it. A collection a play needs must sit
  where krikri searches: beside the playbook (`collections/ansible_collections/...`, the layout a
  role round hard-links), or under COLLECTIONS_PATHS (`ANSIBLE_COLLECTIONS_PATH` /
  `[defaults] collections_path`, whose defaults `~/.ansible/collections` and
  `/usr/share/ansible/collections` are where `ansible-galaxy collection install` puts things).
- Evidence, live-verified against ansible-core 2.21.6 on this box. A tree at
  `<scratch>/site/ansible_collections/ns/col` (galaxy.yml, meta/runtime.yml, one role
  `roles/installed_role`, one python module `plugins/modules/installed_module.py`) called from a
  playbook outside it: real resolves both when the tree is on PYTHONPATH and prints
  `ok: [localhost]` for each, and identically when the tree sits at
  `$HOME/.local/lib/python3.13/site-packages/ansible_collections/ns/col`; krikri prints
  `The role 'ns.col.installed_role' was not found in: ...` and
  `couldn't resolve module/action 'ns.col.installed_module'`. Pointing
  `ANSIBLE_COLLECTIONS_PATH` at the same tree makes krikri resolve the ROLE, which is the
  supported route; the MODULE still does not run (see below).
- Why not support it, all three reasons read together:
  1. It contradicts the invariant above: krikri's answers would become a property of whichever
     ansible bundle the controller happens to have. `HOME` alone decides whether the user-site
     tree exists, so the same playbook would resolve in one shell and not another.
  2. Even COLLECTIONS_PATHS module SOURCES are not executed. krikri runs a collection's python
     module only from the playbook-adjacent tree (`PythonModuleRunner.collection_plugin_source`),
     because that tree is the release the play was handed. Executing the controller's installed
     release instead would mix releases: the module code would be whatever the host has, while the
     argument specs (`data/argspecs.json`), the version gate and the deprecation events stay the
     captured release (see the argspec and version-gate entries around this one). Real never has
     that mismatch because it uses one release for everything.
  3. It would make the test suite a property of the developer machine. The unavailable-module
     accounting and import-gate specs pin their flow by naming REAL collection modules
     (`community.general.redhat_subscription`, `kubernetes.core.k8s`, `openstack.cloud.*`,
     `google.cloud.gcp_*`). Measured on the #2831 branch: with installed trees searched, exactly
     15 of those specs failed on this box, because the ansible pip bundle is installed and krikri
     then EXECUTED those modules instead of reporting them (`unavailable_module_report_test`,
     `unavailable_module_args_finalization_test`, `unavailable_module_looped_args_finalization_test`,
     `empty_loop_unavailable_module_test`, `unresolved_module_hard_stop_test`,
     `collection_awareness_refusal_test`, `tombstoned_module_refusal_test`, and both
     `*_unavailable_module_import_gate_test` specs). No fixture can hide a system-wide root, so
     there is no hermetic version of those specs left.
- Consequence accepted: a playbook that relies on the pip bundle's site-packages tree gets
  role-not-found / couldn't-resolve-module from krikri where real runs it. The fix is on the
  playbook side and costs nothing: `ANSIBLE_COLLECTIONS_PATH=<dir>` (krikri then resolves the
  role), or link the tree beside the playbook as `collections/ansible_collections/<ns>/<coll>`
  (then both the role AND its modules run, the same layout every role round uses).

### Module argument specs are a captured collection snapshot, not the target's installed collection

- `data/argspecs.json` is captured by `scripts/gen_argspecs.py` from the collections installed at
  capture time (CI pins community.docker 5.2.1, community.general 12.5.0, ...), and every run
  replays that snapshot. A host whose distro ships an older collection validates differently under
  real `ansible-playbook`, and a baked table cannot adapt per host. Live case (issue #1319): kpg's
  Ubuntu microVM golden keeps the collections of Ubuntu's `ansible` package - Debian/Ubuntu
  ansible-core puts `/usr/lib/python3/dist-packages` on its collection search path, so
  `ansible-galaxy collection install community.docker` is a no-op there and the reference engine
  runs 3.7.0, which has no `definition`, `wait` or `docker_host|cli_context` at all: a
  `docker_compose_v2` task with `client_cert` alone fails with
  `parameters are required together: client_cert, client_key`, where krikri (the 5.2.1
  snapshot) reports `parameters are mutually exclusive: docker_host|cli_context,
  definition|project_src, definition|files`. The same playbook is byte-identical on both
  engines against community.docker 5.2.1 (this host) and 4.7.0 (kpg's Debian template), so
  the fix belongs in the harness: pin or force the collection versions it installs instead
  of keeping the distro copy.
- krikri-lint inherits the same limit from the same table, but there the comparison itself is
  fixable: ansible-lint resolves the release the controller's own collection search path offers
  first, and a pip-installed ansible-core puts its site-packages `ansible_collections` tree ahead
  of the distro one, so a second, newer copy of a collection there makes every version-sensitive
  `args[module]` verdict differ from the capture (issue #2188: containers.podman 1.21.2 shadowed
  the captured 1.17.0, so upstream accepted a `platform` option krikri-lint reports as
  unsupported). No baked table can follow a controller's install, so `testing/lint/parity.py`
  runs ansible-lint with the capture trees first on its search path
  (`capture_collection_roots`); the parity report is about the captured releases, not about
  whatever else that machine happens to have installed.

### The benchmark's two microVM goldens install different Python interpreters, so a module's missing-library gate can diverge

- `krikri-role-tester`'s rocky microVM pair boots two different goldens: the krikri side is the
  Rocky GenericCloud image plus `python3`/`python3-pip` (`/usr/bin/python3.9`, which imports
  `requests` because the image's `cloud-init` package requires `python3-requests`), while the
  reference side is that same golden plus `python3.12` - added only so ansible-core 2.21.6 can be
  pip-installed on a python3.9 distro. Both engines resolve a module's interpreter by running
  Ansible's `INTERPRETER_PYTHON_FALLBACK` (`command -v` over python3.14 ... `/usr/bin/python3`), so
  the reference host's first hit is the requests-less `/usr/bin/python3.12` where the krikri host's
  only hit is `/usr/bin/python3.9`.
- Live case (issue #1348, `aem_design.nexus`): its `docker_container` task therefore fails on the
  reference side with `Failed to import the required Python library (requests) on localhost's Python
  /usr/bin/python3.12` and on the krikri side with the daemon-connect error the module reaches after
  that gate. krikri's docker SDK import gate probes the same discovered interpreter real's module
  runs under, so given ONE host both engines print byte-identical output (live-verified with the
  role's own playbook: a python whose `import requests` fails as the first fallback candidate makes
  both report the same missing-library message, and a requests-capable first candidate makes both
  reach the same connect error) - a harness asymmetry, not a krikri defect. A rocky host can never
  be identical for both engines: the reference engine needs python3.12 to exist to run at all.
- Live case (issue #1394, `laxathom.passbolt`): `geerlingguy.mysql`'s `Remove MySQL test
  database.` task. The role installs `python3-PyMySQL`, which lands in python3.9's site-packages,
  so the krikri host reaches the module with a driver and the task succeeds, while the reference
  host's discovery picks the driver-less `/usr/bin/python3.12` and the module stops at `A MySQL
  module is required: ...`. krikri's mysql driver gate probes the same
  `discovered_interpreter_python` real's module runs under, so given ONE host both engines print
  byte-identical output (pinned in `test/unit/mysql_connection_test.cr`).
- The fix belongs in the harness: give the reference golden's python3.12 `requests` and
  `PyMySQL` (e.g. `python3.12 -m pip install requests PyMySQL`) so both hosts behave like a
  target that has those libraries installed.
  Do not "fix" it here by probing interpreters that discovery would not pick - that diverges from
  real ansible on every host that does not look like these two.

### `aem_design.aem_license`'s `no_log`-vs-fail-hard divergence is a human security judgment call

- A `no_log: true` task masking a license-key value diverges from Ansible in a way that is
  borderline security-sensitive (fail hard vs. silently proceed on a masking edge case), not a
  clear-cut behavioral bug. Deliberately left unfixed - a human should decide, not an automated pass.

### Role-private custom `action_plugin`s run through the controller's own python3, with a bounded API

- A role's (or the playbook's) `action_plugins/<name>.py` is resolved ahead of a same-named module
  and RUNS on the controller (`src/krikri/python_action_runner.cr`): gzm55.local_ssh_known_hosts
  ships one beside an empty `library/` placeholder (issue #519), amtega.check_platform's
  `_check_platform` has no module at all (issue #411), and yourlabs.remember's `remember.py` is the
  task's only implementation (issue #669). The file is handed to the controller's `python3`, which
  imports the real `ansible.plugins.action.ActionBase`, loads the plugin and instantiates
  `ActionModule` with stub task/connection/play_context objects and a real `Templar` over the task's
  vars; its `run(task_vars=...)` return dict IS the task result, including `failed`/`changed`
  backfill and the action-level error shapes. A plugin that calls `self._execute_module(...)` is
  answered through this engine's own module dispatch, so the inner module really runs on the target
  (issue #399). A playbook-adjacent collection's `plugins/action/<name>.py` takes the same path
  (issue #2821).
- Deliberate limits: this needs a controller `python3` that can import the `ansible` package, and
  the stub objects carry only the `ActionBase`/play-context API surface the plugins in scope use, so
  a plugin reaching into connection internals the stubs do not model fails. When python3 or the
  package is missing the task keeps the historical
  `role-local Python action plugin (...) is not supported by krikri` failure instead of the
  plugin's own verdict; a plugin that raises fails the task with its own error, like real.

### Python connection plugins are resolved but not executed (their tasks fail)

- A custom connection plugin (`ANSIBLE_CONNECTION_PLUGINS`, the playbook-adjacent or a loaded role's
  `connection_plugins/`, a collection's `plugins/connection/`, or `ansible.legacy.<name>`) is found on
  Ansible's own loader paths and is not refused with "the connection plugin 'X' was not found" (issue
  #1457). Its connection lifecycle (`_connect`/`exec_command`/`put_file`/`fetch_file`) is the whole
  transport layer this engine replaces with SSH or local execution, so the plugin's own code never runs
  - and no transport substitution can stand in for it. Every task (and the implicit gathering of facts,
  and handlers) whose effective `ansible_connection` names such a plugin therefore fails, naming the
  plugin:

  `Task failed: the connection plugin 'X' cannot be executed by krikri-playbook (Python connection
  plugins are not supported)`

  This replaced the warning-and-substitute behaviour of issues #1541/#1658: running the task over an
  approximated transport is what made an SSM-style plugin (`ansible_host=<instance id>`) ssh to the
  instance id and report UNREACHABLE, and it silently ignored whatever the plugin really did. Failing
  is the deliberate choice until running the plugin itself is implemented, which means reimplementing
  Ansible's whole connection lifecycle. `containers.podman.podman` and other resolvable collection
  connection plugins take the same failure (they too are Python plugins this engine cannot execute).
  ansible-core's own `winrm`/`psrp` names do as well: no Windows transport exists here, so they are
  refused with this failure instead of being dialled over ssh (issue #2881; see the SSM/Windows
  note above).

### Unimplemented community.general filter long tail (usage-audited, watchlist not backlog)

- Unimplemented: the dict-key filters (`keep_keys`, `remove_keys`, `replace_keys`, `dict_kv`,
  `groupby_as_dict`), the `lists_*` family (`lists_union`, `lists_difference`, `lists_intersect`,
  `lists_symmetric_difference`), `accumulate`, `counter`, `crc32`, `random_mac`,
  `unicode_normalize`, `from_csv`, `from_ini`/`to_ini`, `from_toml`/`to_toml`, `json_diff`,
  `json_patch`, `hashids`, `reveal_ansible_type`, the `to_<time-unit>` family and `to_prettytable`.
- They ARE reachable by a role (that is how `lists_mergeby` was found), but a Sourcegraph audit of
  public GitHub YAML showed real usage is almost nil: hits are dominated by the collection's own
  docs/tests and third-party tutorial/vendored copies. The only remaining real-role hits were one
  `keep_keys`, one `counter` and zero for `dict_kv`/`groupby_as_dict`/`remove_keys`/`replace_keys`/
  `lists_*`, while the same search for `dict2items` matches hundreds of genuine roles.
  `version_sort` was the first live hit and is implemented (issue #3012); the rest stay off a backlog
  on spec and each is implemented on first live hit by a benchmark role.
- **ansible-core builtins** are fully covered: every name in the `KNOWN_FILTER_NAMES` registry
  dispatches (pinned by `conditional_filter_prepass_test.cr`), and the Jinja2-native names ansible
  exposes are implemented too, including `random` (bit-exact CPython `random.Random` for the same
  seed), `rejectattr`, `groupby` and the Windows-only
  `win_basename`/`win_dirname`/`win_splitdrive` (ntpath semantics,
  `src/krikri/variable_substitutor/filter_core.cr`).

### Init systems and package managers

- **`service:` on an upstart host** - detection covers systemd, OpenRC and SysV (Ansible's own branches,
  in its own precedence order), so such a host is never silently driven as SysV, but upstart itself is
  not implemented: its enable path writes an `/etc/init/<name>.override` whose contents depend on the
  initctl version. Fails with a clear "not supported" rather than guessing.
- **`service_facts:` upstart / chkconfig / OpenRC scans** - systemd and SysV (`service --status-all`)
  are implemented and merged Ansible's way; the other three branches are not. On such a host the systemd
  scan still runs and an empty result is correctly reported *skipped*, not as an empty
  `ansible_facts.services` dict.
- **`package:` backends beyond apt/dnf/yum** - detection uses the same path table and priority as
  `ansible_pkg_mgr`, so the module and the fact a role gates on cannot disagree. apt, dnf and yum have
  full backends; zypper's pre-probe surface (community.general.zypper 12.5.0 argument validation, alias
  warnings, early refusals and unchanged result shape) is shared with `plugins/zypper.cr` and mirrors
  the real package action plugin's zypper dispatch (issue #3214), but once zypper is present every
  request that would actually run zypper still fails with the scope-cut "package manager 'zypper' is
  not supported by this engine" (the real module's package work is unported). pacman/apk/pkgng fail by
  name ("package manager 'pacman' is not supported by this engine"). Out of scope: this engine targets
  Ubuntu and RHEL-family hosts only. apk is doubly
  out of reach - Alpine is musl and this engine's glibc-linked plugin binaries cannot execute there, so
  the upload fails before any module runs; a musl plugin build is the prerequisite, not an apk backend.

### Narrowly-scoped module ports removed (issue #1753)

Twelve ports were removed deliberately in 2026-11, not lost. Six remain removed:
`community.rabbitmq.rabbitmq_user`, `community.general.java_cert`,
`community.general.maven_artifact`, `community.general.pacman`, `community.general.pkgng` and
`community.general.elasticsearch_plugin`. Each existed only to close one confirmed divergence, all
of them on hosts or branches unrelated to the Ubuntu/RHEL-family targets this engine supports
(Java/Maven tooling, Capistrano layouts, Elasticsearch installers, and package or platform
managers outside the supported families). Keeping all twelve cost ~3.4k plugin LOC, ~1.9k test LOC
and their divergence-corpus cases for seconds of build time, so the trade-off went the other way. A
playbook using one of the six still removed takes the normal unreachable/unavailable-module path: a
graceful per-task skip plus the corresponding `unreachable unavailable module` exit-code
contribution. The builtin-namespace redirects that used to map
`ansible.builtin.`/`ansible.legacy.` spellings of pacman and pkgng onto their collection modules
went with them.

The other six came back, each because a live role showed the skip was wrong:
- `community.general.snap` (issue #1775): snap is Ubuntu's own package manager and snap.py
  supports check mode, so babisk.kubectl's task ran under `--check` on a host this engine targets
  where krikri skipped it. Full port, with its `ansible.builtin.snap`/`ansible.legacy.snap`
  redirects, in `plugins/snap.cr`.
- `community.general.zypper` (issue #1850, billyrayvalentine.susefirewall on rocky): real RUNS it
  under `--check` and the missing binary is a task failure, which the skip could not reproduce.
  Probe-only port; the probe-only entry later in this file says what it does and does not cover.
- `community.rabbitmq.rabbitmq_plugin` (issue #2228, mrlesmithjr.rabbitmq on rocky, then issue
  #2631): its `get_bin_path("rabbitmq-plugins", required=True)` probe is a task failure that stops
  the host, where the skip let the rest of the role run. The probe-only version then answered a
  plain ok on every host that HAS `rabbitmq-plugins`, so it became a full port
  (`plugins/rabbitmq_plugin.cr`).
- `community.general.zfs` (issue #2531): real runs the module (check-mode supported), so the
  unavailable-module skip diverged on every invocation, not only at the binary probe. The port
  mirrors the real module's constructor probe, create/clone/snapshot/destroy argv, property diff
  and result shape (`plugins/zfs.cr`).
- `community.general.zypper_repository` (issue #2636): real runs the module and its
  `get_bin_path("zypper", required=True)` probe, and refuses it in check mode with the
  module-does-not-support-check-mode line, neither of which a conditional skip reproduces. Full
  port (`plugins/zypper_repository.cr`).
- `community.general.deploy_helper` (issue #2003, mbaran0v.ansible_role_prometheus_nginxlog_exporter):
  ansible-core 2.21 redirects the bare and builtin spellings to this collection module and real
  RUNS it, producing the `deploy_helper` fact the role's next task builds on. Full port
  (`plugins/deploy_helper.cr`, commit 68a5f2106).

### `community.libvirt.virt_net`'s facts/info omit `dhcp_leases` (issue #2635)

- Real's `command: facts`/`info` results carry a `dhcp_leases` list per network: the module calls
  `network.DHCPLeases()` and registers libvirt's own lease structs (`expirytime` as an epoch
  integer, `type` 0/1 for ipv4/ipv6, `mac`, `ip`, `prefix`, `hostname`, `clientid`). krikri drives
  the `virsh` CLI, whose only lease view is `virsh net-dhcp-leases`'s table: its expiry column is a
  LOCAL-time string (no DST-safe epoch) and it has no `prefix` or `type` field of its own (both
  would have to be reverse-mapped from `ipv4`/`ipv6` and an `ip/prefix` string). A reconstruction
  from that table cannot be verified without a live daemon, so the key is deliberately absent
  rather than guessed. Every other fact key matches real exactly - including skipping
  `forward_mode`/`domain`/`macaddress` when the network's XML carries no such element, which is
  what a network without them registers.
- Consequence: a playbook reading `net.dhcp_leases` sees the key undefined under krikri. Closing
  it needs a host with a real libvirtd and a live DHCP lease, to compare
  `virNetworkGetDHCPLeases` against the CLI table entry for entry.

### Arbitrary Python

- **Role-private custom `lookup_plugins/*.py` lookups run on the controller**
  (`PythonLookupRunner`): `lookup('name', ...)`/`query('name', ...)` for a plugin the role ships in
  its own `lookup_plugins/` (or the playbook-adjacent one) dispatches to the controller's own python3
  and runs the plugin's `LookupModule.run(terms, variables, **kwargs)`; a lookup plugin's name IS its
  file name, so no introspection pass is needed. Search roots follow Ansible's loader: the role's own
  directory, the playbook-adjacent one, every role LOADED this run, then the CONFIGURED paths -
  `ANSIBLE_LOOKUP_PLUGINS` when set (it REPLACES the defaults, and `~` is expanded) and otherwise
  `~/.ansible/plugins/lookup` + `/usr/share/ansible/plugins/lookup`. Wired into BOTH templating
  engines separately: the hand-rolled `{{ }}` evaluator's `evaluate_custom_python_lookup` and the
  krikri-jinja side (`krikri_jinja_lookups.cr`, which also serves `query()`/`q()`). The interpreter is
  that same python3, retried once under the interpreter `ansible-playbook` itself runs under when the
  PATH one cannot import `ansible` (the pipx/Homebrew layout). A controller with no `ansible` package
  at all (the normal krikri deployment) still runs a plugin whose imports are the common ones - the
  wrapper installs a built-in stand-in for `ansible.plugins.lookup.LookupBase`/`AnsiblePlugin`,
  `ansible.errors` and `ansible.utils.display.Display`, the same shim approach the module runner uses
  for `module_utils` on a bare target. What still degrades to undefined/`[]`: no python3 at all, a
  plugin importing more of ansible than the stand-in (e.g. `ansible.module_utils`), or no
  `LookupModule` class; a plugin that RAN and raised fails the task with its own error, like real.
  Two pieces of Ansible's environment are reproduced because real plugins use them when ansible IS
  installed: `self._loader` is a real `DataLoader` (so `find_file_in_search_path` resolves through
  `ansible_search_path`), and `self.set_options()`/`self.get_option()` work off the plugin's own
  `DOCUMENTATION` (under the stand-in only values the plugin set itself resolve, since reading
  `DOCUMENTATION` needs PyYAML). The one piece that cannot be is a `Templar`: `self._templar` stays
  `None`, so a plugin that templates through it fails instead of resolving (ansible-core refuses to
  render strings it did not mark itself, so a stand-in would silently return unrendered text).
- **Custom `vars_plugins/` plugins run once, at inventory-parse time** (`PythonVarsRunner`): legacy
  `.py` files under the playbook-adjacent `vars_plugins/`, the `ANSIBLE_VARS_PLUGINS` list (it
  REPLACES the defaults, and `~` is expanded) or `~/.ansible/plugins/vars` +
  `/usr/share/ansible/plugins/vars` have their `VarsModule.get_vars(loader, path, entities)` called
  with ansible's own `Host`/`Group` objects and ansible's per-host precedence (a plugin's vars beat
  inline inventory vars and group_vars-file values; a host_vars-file value beats the plugin).
  `REQUIRES_ENABLED` plugins run only when named by `ANSIBLE_VARS_ENABLED` (default
  `host_group_vars`). Deliberate limits: role-adjacent `vars_plugins/` are not scanned (roles load
  after the inventory), and a plugin whose `get_vars()` raises is warned about with its vars dropped
  instead of aborting the run the way ansible does. Not scanning them also means their controller
  side effects are skipped: `gekmihesg.openwrt` (pulled in by `itdoginfo.domain_routing_openwrt`)
  ships a `vars_plugins/monkeypatch.py` that patches `ActionBase._configure_module` for an older
  ansible-core return shape, so ansible-core 2.21.6 dies at Gathering Facts with "not enough values
  to unpack (expected 4, got 2)" while this engine runs the play; with that plugin file removed real
  ansible's output is byte-identical to this engine's (issue #1844). Reproduced in-process against
  that role over a local connection for issue #1908, the same divergence re-filed: there is nothing
  to match, because the crash comes from a plugin patching ansible's own controller classes at an
  arity this engine does not have.
- **Arbitrary-Python-module support reads sources from the playbook tree, never from installed
  collections**: a module with a resolvable source RUNS on the target with the target's own python3
  through the py_module plugin. The sources are a role's own `library/` (any file basename, matching
  Ansible's legacy module finder), every role loaded this run, the playbook-adjacent `library/`,
  the configured `[defaults] library`/`ANSIBLE_LIBRARY` path, and a module file in the
  playbook-adjacent `collections/ansible_collections/` tree (an FQCN, or a bare name one of the
  task's `collections:` scope answers). Still cut: a module reference with NO source anywhere
  (parse-time warning, and exit 4 for a reachable one - Ansible's own code for refusing a playbook
  it can't resolve a module for) and every module that lives only inside an INSTALLED collection
  (next bullet). The exit-status half stays divergent for source-less modules: WHICH TASKS RUN
  differs (Ansible refuses at parse time and runs nothing; this engine runs the rest of the play),
  not the exit status a caller sees.
- **Installed collections and collection filters, same cut** (e.g. the `bodsch.*` author's
  `bodsch.core`/`bodsch.systemd` collections): Ansible runs these as ordinary Python from the
  installed tree, so a MODULE reference there reports "unavailable modules" and skips the task
  (real runs it; this is the not-found direction of issue #2831), while a FILTER reference fails
  with Ansible's own "No filter named 'x'." rather than silently passing the operand through
  un-filtered (`PythonFilterRunner` is scoped to role/playbook `filter_plugins/`, so a collection's
  `plugins/filter/` is not executed here, adjacent tree included). A module whose source sits in the
  playbook-adjacent collection tree DOES run, like a role's own `library/` file. Every `bodsch.*`
  role calls at least one of these, so that author's roles keep diverging by design.

### Fact caching

- **Two on-disk backends: `jsonfile` and `community.general.pickle`** (`src/krikri/fact_cache.cr`,
  `src/krikri/fact_cache_pickle.cr`). The pickle codec reads `pickle.dump(protocol=2)` files and
  writes ones ansible-core can load, so one cache directory warms both engines (issue #1838).
  `redis`/`memcached` would need real client libraries this project doesn't carry; the built-in
  `memory` backend needs no support at all (this engine's in-run `@facts` store already IS that).
- **The pickle reader is an allowlist, not an unpickler.** It accepts the value-building opcodes
  (`dict`/`list`/`tuple`, strings, ints, floats, booleans, None, memo back-references) plus
  `GLOBAL`/`NEWOBJ`/`REDUCE`/`BUILD` restricted to ansible's own datatag/unsafe modules, where the
  class operand is only a marker that is never imported or called: `NEWOBJ` unwraps the string the
  tagged class wraps, which is how ansible stores a `set_fact: ... cacheable: true` value
  (`_AnsibleTaggedStr`, with its `_AnsibleTagsMapping`/`Origin` bookkeeping discarded). A pickle
  needing anything else - `bytes` (pickled via `_codecs.encode`), a set, an unrelated class,
  protocol 4+ - is refused whole. That is deliberate: an accepted opcode cannot import or call
  anything, so an attacker-controlled cache file can at worst be a cache miss.
- **An entry krikri cannot parse is never overwritten.** The run's facts are merged over whatever
  the read returned, so writing after a failed read would replace another engine's entry with a
  narrower fact set; such a host re-gathers and its file is left alone. Only a structurally valid
  pickle in an unsupported shape is preserved: a file that does not start with the `PROTO` opcode
  (a `jsonfile` entry left behind by a backend switch) or one that is truncated / not a mapping is
  replaced, so a bad entry heals instead of wedging the host forever.
- **The cache settings come from `ANSIBLE_*` env vars only.** `ANSIBLE_CACHE_PLUGIN`,
  `ANSIBLE_CACHE_PLUGIN_CONNECTION`, `ANSIBLE_CACHE_PLUGIN_TIMEOUT` and
  `ANSIBLE_CACHE_PLUGIN_PREFIX` are honored; the `[defaults] fact_caching*` ini keys are not read,
  even though krikri reads other `ansible.cfg` keys (`src/krikri/fact_cache.cr:8-10`). A project
  whose only cache configuration is in `ansible.cfg` therefore runs uncached here.
- **A corrupt cache file aborts the run in ansible but is only a miss here.** Live-verified against
  2.21.6 with a corrupted `jsonfile` entry: real prints
  `[WARNING]: error in 'jsonfile' cache plugin while trying to read <path> :
  b'Expecting value: ...'. Most likely a corrupt file, so erasing and failing.`,
  deletes the entry and exits 1 with `[ERROR]: The cache file <path> was corrupt, or did not
  otherwise contain valid data. It has been removed, so you can re-run your command now.` (the
  `ValueError` branch, which covers jsonfile). A pickle that fails to load takes the generic
  `[ERROR]: Error while accessing the cache file '<path>'.` branch instead, exits 1 and is left in
  place. krikri re-gathers and writes a fresh entry either way (except for a structurally valid
  pickle in an unsupported shape, which it leaves alone, above). Deliberate: a cache must never
  fail a play.
- **Every applied fact layer is persisted, with real's tagged encoding for a cacheable
  set_fact, but the gathered facts keep this engine's KEY ORDER.** ansible writes every action's
  `CACHEABLE_FACT` layer through `VariableManager.set_host_facts`, so a `set_fact: ... cacheable:
  true`, a task-level `setup:`/`gather_facts:` or `package_facts:` result and the implicit gather
  all land in its cache file; krikri does too (merged over the entry's raw on-disk payload, so a
  tagged value keeps its tags across rewrites), reading a real-written entry by decoding its
  serialized tagged objects. A cacheable set_fact's values are written with real's tagged
  serialization (`Origin`/`TrustedAsTemplate` tags, sorted keys); an explicit `setup:`/
  `package_facts:` result is plain JSON. What still differs is a gather payload's fact ORDER: real
  writes the setup module's own insertion order (which moves with `PYTHONHASHSEED`, so the corpus
  pins it at 0), this engine writes its facts plugin's order. Re-ordering the gatherer to emulate
  setup.py's insertion order is deferred, not dropped: it is a separate, very wide change (see the
  #2840/#2841 case NOTES). A `set_fact` value read from a top-level fact keeps real's `Deprecated`
  tag, which this engine does not model.
- **Cache files are written atomically and mode 0600; ansible's are 0644**, so the controller's
  environment (`ansible_env` carries tokens) is not world-readable. Both engines read either mode.
  File naming matches ansible's `_sanitize_key` (a host name carrying `/`, `..`, `<`, `>`, `|`
  becomes a sha256 of the key), so both engines find the same file in a shared directory.
- A shared cache can still make two runs differ by one `ok` when only one side starts warm;
  normalize comparison runs with `ANSIBLE_GATHERING=implicit` or a cleared cache (the #1691
  four-way delta; see the SSM console-parity baseline above).

### Templating

- **A `Markup` piped through a JSON-level string filter comes back a plain str.** Real keeps
  markupsafe's subclass through `trim`/`upper`/... (`soft_str` returns a Markup unchanged), so
  `{{ ('<b>' | safe) | trim | type_debug }}` says `Markup` there and `str` here. A variable read and
  the filters that report a value's own type (`type_debug`, `string`, `splitext`, `tojson`) do keep
  the type (issue #2890); the remaining gap is the string filters' own return class.

### `replace:` pattern syntax is checked by a targeted Python-re scanner, not a full re._parser port

`ansible.builtin.replace` compiles `regexp:`/`after:`/`before:` with Python's own `re`
module, outside its `except re.error` - so a pattern Python rejects kills the module ("Task
failed: Module failed: <re.error text>"). PCRE2 (krikri's engine) accepts a superset of Python's
syntax, so krikri runs a left-to-right Python-re scanner over each pattern first
(`plugins/replace.cr`, `PythonPattern`) and translates PCRE2 compile errors to Python's
wording/position where the mapping is exact.

Covered with real-verified messages: the PCRE group-name spellings `(?<name>...)`/`(?'name'...)`
and every other extension char Python rejects (`(?R)`, `(?&`, `(?|`, `(?1`, ...), the inline-flag
section rules (including the str-pattern `L`/`a`/`u` checks, negation and global-flag placement),
PCRE-only escapes (`\e`, `\z`, `\K`, `\h`, `\G`, `\C`, `\c`, `\o`, `\p`, `\Q`, `\x{...}`)
with the class-context rules for `\A`/`\B`/`\Z`/`\g`, `\uXXXX`/`\Uhhhhhhhh` (Python accepts,
PCRE2 does not - rewritten to `\x{...}`), Python's `\Z` absolute-end anchor, duplicate and
malformed group names, `(?P=name)` resolution, numeric group references and octal escapes
(`\8`/`\9` included), POSIX-class-like `[` inside classes, character-class ranges over escapes
and reversed ranges, Python's fixed-width look-behind rule, and a backreference (numeric, named or
a conditional) to a group defined inside the same look-behind subpattern - Python refuses those and
PCRE2 compiles them and matches nothing, so krikri used to report `ok` where real fails (fixed:
`PythonPattern.lookbehind_floors`).

Two PCRE2 representational limits remain. PCRE2 caps a quantifier bound at 65535 while Python's re
accepts every bound below MAXREPEAT (4294967295): single-token atoms above the cap are
chunk-expanded, but a grouped/alternation atom (or a bound needing more than 16,000 chunks /
PCRE2's 16-bit link size) keeps PCRE2's refusal where Python compiles. And a fixed-width look-behind
wider than 65535 is accepted by Python (up to MAXCODE 4294967295) but refused by PCRE2, so those
patterns fail under krikri too.

`\N{...}` character names resolve from a baked table (`src/krikri/unicode_names_data.cr`,
generated by `scripts/gen_unicode_names_data.py` from Python's `unicodedata` plus the formal
aliases in `scripts/data/NameAliases-<version>.txt`) and are rewritten to PCRE2's `\x{...}`.
lookup's own case rules are kept: table names and aliases are case-insensitive, Hangul syllables
and the `CJK UNIFIED IDEOGRAPH-XXXX` hex are verbatim (leading zeros tolerated), and a name lookup
refuses - a named sequence included - is `undefined character name` with re's position, as are
`missing {`, `missing character name` and `missing }, unterminated name`. The table is only as
current as the Python it was generated from: regenerate it when ANSIBLE_TARGET_VERSION moves to a
core whose Python ships a newer `unidata_version` (`--check` reports drift, and the generator
refuses a NameAliases file that disagrees with the interpreter).

The surrogateescape twin for undecodable bytes under `encoding:` is the private-use codepoint
U+F780+(byte-0x80) rather than Python's U+DC80+(byte-0x80), because PCRE2 aborts a match whose
subject holds raw surrogates; one undecodable byte is one character to the regex either way and the
byte round-trips on write. The collision risk is the one real carries itself, just in a different
range.

### Cosmetic differences (both engines fail; only the wording differs)

These change no outcome and no recap. Listed so they aren't re-reported as bugs, not
because anyone intends to fix them.

- **An erroring task NAME prints an inline marker instead of Ansible's warning.** When a task's
  `name:` itself fails to template (e.g. it reads an undefined `_latest_release.json`), Ansible emits
  `[WARNING]: Encountered 1 template error` and the task runs on; krikri runs it too but renders an
  inline `<< error ... >>` banner marker in the task header instead of the warning line. No outcome or
  recap changes (found via `coopdevs.backups_role`).

### Test-environment notes: output that is nondeterministic by nature

- **`samba-tool` stderr differs on every run (`uspdev.sambadc`).** A failed `samba-tool domain
  provision` embeds python log timestamps, pids, ASLR-randomised stack-frame addresses and a random
  "first record" in the LDB repack lines in its JSON `stderr`. Two runs of real Ansible differ from
  each other the same way, so `krikri-role-tester` masks these in `Compare::MASKS`
  (`samba-log-timestamp`, `samba-pid`, `samba-stack-address`, `samba-repack-record`). Not a krikri
  gap; the Samba 4.15 token-stack panic itself reproduces identically on both engines.

- **Host-key fingerprints and `stat` timestamps differ per host (`HomeSecExplorer.sshaudit`).** The
  role regenerates SSH host keys, so the `ssh-audit` `(fin) ssh-ed25519/ssh-rsa: SHA256:...` lines
  echoed by its results `debug` loop are random on every host, and the `with_items` dump of
  `find`/`stat` results for the removed host keys carries `atime`/`mtime`/`ctime` of the moment they
  were created. The ansible and krikri runs are on different hosts, so these values cannot match;
  the structure around them (item repr, `__hsesa_sshaudit_out` var dump) does. Not a krikri gap.

- **Mounting tmpfs over `/tmp` kills real Ansible's own module run (`hannseman.raspbian`).** Ansible
  unpacks each AnsiballZ payload into `/tmp/ansible_<module>_payload_*`; `mount:` of a tmpfs on `/tmp`
  hides that directory mid-run, so ansible-core fails with "Module result deserialization failed" and
  stops the play (exit 2), leaving every later task unapplied (warm run then shows `changed` where
  krikri shows `ok`). krikri's plugins are standalone binaries with no payload in `/tmp`, so the mount
  succeeds and the play continues. An artifact of Ansible's execution model, not a krikri gap.

- **`mount_facts`' repeat-mounts warning order differs between podman containers (#1236).** The
  warning prints a source's mount points in the order the source file lists them (Ansible's
  `handle_deduplication` keeps `mounts_by_source` insertion order and never sorts), and `/etc/mtab`
  is `/proc/self/mounts`, whose order podman randomises per container for the mounts it injects
  (`/etc/hosts`, `/etc/hostname`, `/etc/resolv.conf`, `/dev/shm`, `/run/.containerenv`). Two
  containers started from the same image list them in different orders, so the kpg harness's two
  containers disagree on those entries while everything else in the list matches. Running both
  engines inside one container produces byte-identical warnings, so this is not a krikri gap; the
  generator would need a mask for that list's order, as it already has for other per-process
  orderings.

- **A failed `npm install` names a per-run debug log (kpg npm cases, issue #1374).** npm writes its
  debug log to `$HOME/.npm/_logs/<YYYY-MM-DD>T<hh>_<mm>_<ss>_<ms>Z-debug-0.log` and repeats that path in
  the last line of its stderr ("A complete log of this run can be found in:"), which Ansible carries into
  the result verbatim (raw in `stderr`/`stderr_lines`, and inside the sanitized `msg`). The stamp is the
  wall-clock moment npm started, and the two engines run in two containers seconds apart, so it can never
  match byte for byte - two runs of real Ansible disagree the same way. Every other field of that failed
  result already matches (`cmd`, the sanitized `msg` text, `stderr`, rc and the recap), so this is not a
  krikri gap: the generator needs a mask for the `_logs/<timestamp>-debug-0.log` component, like the ones
  it has for its other per-run values. The rest of the diff this issue originally showed (krikri's raw,
  unsanitized `msg` and a bare `install` as `cmd`) was a real engine gap, fixed with the sanitiser in
  issue #1372. The same value turned up in a real-role round (#1970, `igami.zigbee2mqtt`), where the
  round harness still needs its own `Compare::MASKS` entry; krikri's divergence corpus normalizes the
  stamp through `Krikri::DivergenceTranscript` instead, so a case can pin the rest of an npm failure's
  transcript without pinning the wall clock of its capture.

- **`file:` with `state: touch` diffs wall-clock timestamps (kpg file cases, issues #1503/#1759/#1807).**
  Under `--diff` the module prints `initial_diff()`'s payload, and its `atime`/`mtime` entries are the
  file's own stat times plus the "now" Ansible reads immediately before applying `utime`
  (`update_timestamp_for_file`). For a NEW path the hunk carries a pair on both sides (the
  just-created file's times as the before side, next to the `absent -> touch` transition). Those
  floats are the wall clock at each engine's own run moment, so the two containers' runs - and even
  two runs of real Ansible - can never agree on them byte for byte. Every other line of that hunk
  already matches (the key order, the state transition, the hunk's line counts), so this is not a
  krikri gap: the generator needs an epoch-seconds mask (`\d{10}\.\d+`) like the ones it has for its
  other per-run values. `test/integration/touch_result_shape_test.cr` pins the shape such a mask
  anchors on. The chaos re-file (#1759, playbook `000005-multi-expect-chaos`) is the same hunk under
  a wrong-typed integer `path` plus `follow`/`modification_time_format`: both engines coerce the int
  to `"5"` and print identical hunk lines apart from those floats. The happy-path re-file (#1807,
  playbook `000000-multi-gather_facts-happy`, check mode) is the EXISTING-path variant: the before
  pair is the file's pre-run stat (whose atime belongs to the container image and never moves on a
  normal write, so the two engine images report ages hours apart), the after pair is one shared
  "now" read at the run moment, and the `file -> touch` transition, key order and every other line
  match.

- **`assemble:`'s controller-side diff names a per-run staging file (kpg assemble cases, issue
  #1539).** With `remote_src` falsy under `--diff`, Ansible's assemble action assembles the fragments
  into a `tempfile.mkstemp` file in its own `~/.ansible/tmp/ansible-local-<pid><rnd>/` and heads the
  diff's after side with that path (`_get_diff_data(dest, path, ...)`), so `+++ after:` carries a
  name drawn at random by Ansible's Python runtime - two runs of real Ansible differ in exactly those
  characters. Everything else in the hunk (the bare `--- before` for a not-yet-existing dest, the
  body, `changed`) matches byte for byte, so this is not a krikri gap: the generator's
  `ansible-local-<rnd>/tmp<rnd>/` mask requires a trailing path separator, which the template-shaped
  header has (staged dir plus the source's basename) but the assemble one does not (the staged FILE
  is the last component), so that mask needs to accept the end of the path too.
  `test/integration/assemble_test.cr` pins the file-shaped header so such a mask keeps a stable
  anchor. The same task's `backup: true` leaves `<dest>.<pid>.<timestamp>~` behind, and that name
  embeds each engine's own process id and run moment, so the harness's state diff (which does not
  apply `ByteDiff::MASKS`) reports it on every run; the backup's content, size and mode already
  match (Ansible's `backup_local` copies with `shutil.copy2`, so a 0444 destination leaves a 0444
  backup, which krikri now reproduces).

- **`copy:`'s content diff names a per-run staging file for a FALSY content (kpg copy cases, issues
  #2050/#2073).** Under `--diff`, `_get_diff_data` heads the after side with the destination only
  when the task's `content` value is truthy; a falsy one (the empty string, or an empty
  mapping/list) falls through to the staged `tempfile.mkstemp(prefix='.')` file, so `+++ after:`
  carries `<DEFAULT_LOCAL_TMP>/ansible-local-<pid><rnd>/.<rnd>` - a name drawn at random by
  Ansible's Python runtime, and two runs of real Ansible disagree on exactly those characters.
  Everything else in the hunk (the `--- before` dest header, the body, `changed`) matches byte for
  byte, so this is not a krikri gap: krikri reproduces that path's shape
  (`Krikri::LocalTmp.staged_dotfile`), while the generator's staged-path mask only accepts a
  `tmp<rnd>` component (the template/assemble shapes) and not the copy action's `.<rnd>` file, so
  that mask needs to accept the dotfile shape too. The kpg copy cases re-filing it (#2073's
  `000025-multi-copy-happy`, check mode, an empty `content:`) are the same hunk: both engines
  print `ansible-local-<pid><rnd>/.<rnd>`, two runs of real Ansible differ in the same two
  components, and the issue's transcript has every other line (delegation, the second copy's
  dest-headed hunk, the recap) matching byte for byte.
  `test/integration/copy_diff_header_test.cr` pins it, and the divergence corpus case
  `2050-kpg-copy-check-diff-empty-content` replays it with the random components normalized.

- **`known_hosts:`'s check-mode diff hashes the host with a per-run salt (kpg known_hosts cases,
  issue #2053).** Under `--check --diff` with `hash_host: true`, the hunk's only content line is
  `|1|<salt>|<digest> ssh-ed25519 <blob>`: `hash_host_key` draws that salt from `os.urandom(20)`
  before the lookup, and the check-mode exit inside `enforce_state` prints the diff for the key it
  just hashed. Every run - of either engine - prints a different field, so the two sides can never
  agree there byte for byte. Everything else in the output matches (the `--- before: /dev/null` and
  `+++ after:` headers, `changed`, the task order, the recap), so this is not a krikri gap: the
  generator needs a mask for the two 28-character base64 fields the hashed host is made of (20
  bytes each, one `=` pad, still followed by the untouched key type and blob).
  `test/integration/key_order_accounts_test.cr` pins that shape, and the check-mode exit's
  `[changed, diff]` result, so a mask has a stable anchor.

- **`hostname:`'s `--diff` before side is the run host's own name (kpg hostname cases, issues
  #1547/#1550).** The module's diff is the text-string pair `hostname = <name_before>` /
  `hostname = <name>` (the shape issue #1504 fixed), and `name_before` is whatever the run host
  currently calls itself. The kpg harness runs each engine in its own podman container with
  podman's default hostname (the container's own 12-hex id), so the two sides name two different
  machines and can never agree - two real Ansible runs in two containers disagree the same way
  (the generator's own `--control` noise check, real ansible on both sides, reproduces exactly that
  one line and nothing else). Starting the engine pair with one shared `--hostname` makes the whole
  run byte-identical, and every other line of the hunk (the `--- before`/`+++ after`/`@@ -1 +1 @@`
  framing and the after side) already matches, so this is not a krikri gap: the generator needs a
  mask anchored on `hostname = ` plus that value. `test/integration/hostname_test.cr` pins the
  hunk's shape and that the before value is the run host's own hostname;
  `test/integration/hostname_param_coverage_test.cr` pins the same before side with an explicitly
  container-id-shaped hostnamectl shim, so the mask's anchor stays stable even where the build
  host's own name has another shape.

- **`yum_versionlock`'s locklist carries yum's own wall-clock comment (kpg yum_versionlock cases,
  issues #1708/#1712/#1716).** `community.general.yum_versionlock` never writes
  `/etc/dnf/plugins/versionlock.list` itself - it shells out to `yum -q versionlock add`, and on DNF
  hosts that plugin prepends its own comment to the entry line: a blank line, then
  `# Added lock on Mon Nov 23 09:58:36 2026`, then `sed-0:4.9-5.el10.*`. The stamp is the wall
  clock at the moment yum ran, so the two engines' containers, started and run seconds apart, can
  never produce the same file bytes - two runs of real Ansible disagree identically. Everything
  else about that file (the blank line, the entry line, its mode and size) already matches, and
  krikri runs the module's own command, so this is not a krikri gap: the generator's host-state
  oracle, which sha256s file contents without applying `ByteDiff::MASKS`, needs to drop or
  `<TIME>`-normalise the `# Added lock on ...` comment line before hashing that path.
  `test/unit/yum_versionlock_test.cr` pins the delegation the mask anchors on (krikri lets yum
  write the timestamped block, adds nothing itself, and skips the add for an already-locked
  package).

- **`known_hosts`'s `hash_host` entry is salted randomly on every run (kpg known_hosts cases, issues
  #1784/#1785/#1787).** With `hash_host: true` the module rewrites the entry's host field as
  `|1|<salt>|<digest>`, where the salt is 20 fresh bytes from `os.urandom(20)` and the digest is
  HMAC-SHA1(salt, hostname) (known_hosts.py's `hash_host_key`), so both the line it writes and the
  `--diff` hunk echoing it carry a value drawn at the moment the module runs. krikri reproduces
  Ansible's algorithm exactly - same 20-byte salt, same HMAC-SHA1, same base64 fields
  (`KnownHostsKey.hash_host_line`) - which is why two runs of real Ansible disagree on it just like
  Ansible disagrees with krikri (the real run and its check-mode re-file printed four different
  salts). Everything else about that hunk matches byte for byte (`--- before: /dev/null`, the
  `+++ after:` path, `@@ -0,0 +1 @@`, the key type and blob, `changed`), and ssh treats any `|1|`
  entry for the host as equivalent, so this is not a krikri gap: the generator's stdout comparison
  needs a mask for the `|1|<salt>|<digest>` field (both 20-byte fields are 28 base64 characters with
  one `=` pad, so an anchored, fixed-width mask stays off the rest of the line), and its host-state
  oracle needs the same normalisation before hashing a known_hosts file, like the `<TIME>` rule it
  needs for yum_versionlock's comment above. `test/unit/known_hosts_key_test.cr` pins the field's
  shape and that the digest really is HMAC-SHA1 over the decoded salt and hostname, so such a mask
  keeps a stable anchor.

- **The kpg state oracle's `#ports` section sees the guest's own transient UDP sockets.** The snapshot reads `/proc/net/udp` and keeps every socket in
  state `07`, which covers an unconnected outbound socket a boot-time service has open (an NTP or
  DNS query from `systemd-timesyncd`/`systemd-resolved` sits at `0.0.0.0:<ephemeral>` until its
  reply arrives) as well as a real listener. Only the before/after DELTA is compared, so such a
  socket closing during one engine's window reads as `port removed` on that side alone even though
  the engine did nothing: the two VMs boot at different moments, so only one snapshot can catch it.
  The generator's own `--control` noise check (real `ansible-playbook` on both hosts, same playbook
  and check mode) reports the same class of line - that replay's was `port added /proc/net/udp
  00000000:<ephemeral>`, the issue's `port removed` - while stdout, stderr and the recap stay
  identical, so two real Ansible runs disagree here the same way and this is not a krikri gap. The
  generator must stop treating a wildcard-bound ephemeral-port UDP entry as host state (or let the
  guest settle before the before-snapshot) before that half of the oracle is trusted on a freshly
  booted host.

- **The kpg state oracle counts a `tempfile` module's own random name as a file-tree change (kpg
  multi-template, multi-tempfile-chaos and multi-tempfile-happy cases, issues #1803, #1812 and
  #2357).** The multi-template playbook's second play runs
  `ansible.builtin.tempfile` with `path: /tmp/kpg-work`, `prefix:
  kpg.` and `suffix: .tmp`, and both engines create exactly one empty 0600 file there - but
  mkstemp's eight random `[a-z0-9_]` characters sit between the prefix and the suffix, so the
  name differs on every run by construction. The oracle lists that path in its `#files` and
  `#hashes` sections (unlike the engines' own staging prefixes, a module's requested output
  cannot be pruned), so both deltas read `file added f 0 0 600 0 /tmp/kpg-work/kpg.<rnd>.tmp` and
  `hash added e3b0c442...` with nothing but the random run mismatched, while stdout, stderr and
  the recap stay byte-identical. The multi-tempfile-chaos playbook asks for the same module with
  `state: file` and the same existing directory as `path:` but the module's DEFAULT `ansible.`
  prefix and no suffix, and both engines leave exactly one empty 0600 `ansible.<rnd>` file there,
  so its real-mode row's only delta is that name as well. The generator's own `--control` noise
  check (real `ansible-playbook` on both hosts, same playbook and check mode) reports the same
  `state:9b6901ec1080` signature for both playbooks - live-reproduced for multi-tempfile-chaos on
  ansible-core 2.21.6, whose two reference hosts left `ansible.32d_ef_x` and `ansible.3ljxvm2u`
  with the same empty hash - so two real Ansible runs disagree here identically and no krikri
  change can match it. The oracle needs to normalise a mkstemp-shaped name - the same
  eight-character run its `ByteDiff::MASKS` already drops from tempfile's failure message - before
  comparing or hashing that path. The multi-tempfile-happy playbook (issue #2357) reaches the same
  limit through the shape the current state mask misses: it asks for `prefix: kpg.` with no
  `suffix:` at all, so mkstemp's eight random characters run straight into the end of the name
  (`/tmp/kpg-work/kpg.<rnd>`) and the mask's custom-prefix branch, which requires a deterministic
  suffix after those characters, never matches it - while everything else in that playbook's state
  delta is byte-identical on both engines (the template render's 28 -> 31 bytes and its sha256 under
  `/tmp/kpg-work/dest-0400.txt`, `lookup-sideeffect.txt`, `retry.count`). Live-verified on
  ansible-core 2.21.6 with a `connection: local` playbook: two real `ansible-playbook` runs of that
  exact `path:`/`prefix:`/`state: file` task on one host left `kpg.nfa0utyi` then `kpg.ni93jtlp`,
  both empty 0600 files, and krikri left `kpg.egfqhz6h` with the same shape, mode and size - so two
  real Ansible runs disagree here identically and no krikri change can match the name. What krikri
  owns is pinned in-process by
  `test/integration/tempfile_test.cr` (the name's shape and the on-disk 0600 mode and empty size
  that the oracle's `f ... 0 0 600 0` and `e3b0c442...` lines report, with and without an explicit
  `path:`/`prefix:`).

- **The kpg state oracle hashes the crontab installer's own per-run header (kpg cronvar cases, issue
  #1854).** `community.general.cronvar` without `cron_file:` reinstalls the user crontab through
  `tempfile.mkstemp(prefix="crontab")` plus `crontab <file>`, and the vixie `crontab` binary writes
  the staged path and the wall clock into the crontab file itself (`# (/tmp/crontabXXXXXXXX installed
  on Thu Nov 26 14:17:07 2026)`). The cronvar-chaos #22 task's `insertbefore: cctyml` names a
  variable the (empty) crontab does not hold, which real cronvar drops while still reinstalling, so
  both engines leave the same empty 194-byte 0600 root:crontab `/var/spool/cron/crontabs/root` - the
  oracle's `file added f 0 997 600 194` line matches - but the two header stamps differ, so its
  `hash added` lines never can. The generator's own `--control` noise check (real
  `ansible-playbook` on both hosts, same playbook) reports exactly the same hash-only state diff -
  the `file added f 0 997 600 194` line identical on both sides, the two `hash added` values
  different - so two real Ansible runs disagree here identically and no krikri change can match it.
  The happy-path sibling (issue #2160, `name: ysjtdi` / `value: bejgyy` against an empty crontab)
  hits the same limit at 208 bytes: 194 bytes of installer header plus the module's own 14-byte
  variable line, so the oracle's `file added f 0 997 600 208` line matches exactly - the bodies
  agree - and only the two `hash added` values differ, with the same `--control` result.
  The oracle needs to normalise the crontab header's staged path and timestamp before hashing that
  path. What krikri owns is pinned in-process by `test/integration/cronvar_test.cr`: an emptied
  crontab is staged as an empty file at Ansible's 20-character `/tmp/crontabXXXXXXXX` path (a longer
  File.tempfile name and the old `"\n"` body changed the installed file's size, and the newline made
  `crontab -l` list a blank line), and a rendered one is staged verbatim at that same path - 14 bytes
  for the happy-path task's line, the only part of the installed file krikri can own.

- **Real ansible's own `async_status: mode: cleanup` deletes its job file under `--check`, so the kpg
  check-mode oracle counts a shared mutation as a krikri finding (kpg multi-apt_repository case,
  issue #1804, `check-mode:3bb5f161acaf`).** The playbook's second play runs
  `ansible.builtin.async_status` with `jid: kpgjob` and `mode: cleanup` against the fixture's
  pre-seeded `/root/.ansible_async/kpgjob`. `async_status.py` declares `supports_check_mode=True`
  (since 2.17) yet unlinks the job file for `mode=cleanup` with no `module.check_mode` gate, so a
  real `--check` pass really does delete it: live-verified on ansible-core 2.21.6 with a minimal
  `connection: local` playbook whose `ANSIBLE_ASYNC_DIR` holds the seeded file (task `ok`, file
  gone). Both engine deltas are byte-identical (`file removed f 0 0 644 105
  /root/.ansible_async/kpgjob` and `hash removed d7b93f61...`) with stdout, stderr and the recap
  matching - which is what the oracle's own `--control` noise check reports with real
  `ansible-playbook` on both hosts (`raw_identical: true`, still `check_mode_mutated: true`, the
  same two-block diff). So no krikri change can silence it: a check-mode skip is what would break
  parity, and the ansible-side delta alone keeps the row divergent. The oracle needs to prune each
  home's async dir (`~/.ansible_async`, engine control-side state like the `~/.ansible` staging root
  already pruned) before judging a check-mode delta. What krikri owns - `mode: cleanup` removing the
  job file even when `_ansible_check_mode` is set, returning ansible's ok/`erased` shape - is pinned
  in-process by `test/unit/async_status_plugin_test.cr`.

- **`community.general.kernel_blacklist` creates its blacklist file before any check-mode gate, so the
  kpg check-mode oracle counts a shared mutation as a krikri finding (kpg multi-kernel_blacklist
  case, issue #1860, `check-mode:d1557ebab536`).** `kernel_blacklist.py`'s `__init_module__` opens a
  missing `blacklist_file` for append before the state and check-mode gates (the write lives in
  `__quit_module__` behind `not self.module.check_mode`), so a real `--check` pass really does create
  the empty `/etc/modprobe.d/blacklist-ansible.conf`: live-verified on ansible-core 2.21.6 with a
  minimal `connection: local` playbook (task `changed`, a 0-byte file left on disk). Both engines'
  deltas are byte-identical (`file added f 0 0 644 0` plus `hash added e3b0c442...`), with stdout,
  stderr and the recap matching - which is what the generator's own `--control` noise check reports
  with real `ansible-playbook` on both hosts (`raw_identical: true`, still `check_mode_mutated:
  true`, the same two-block diff). So no krikri change can silence it: a check-mode skip would break
  parity (ansible reports the creation as changed and `lines` as the empty file) and would leave the
  ansible-side delta alone in the oracle, which still counts a one-engine mutation as a finding. The
  oracle needs to treat a check-mode mutation both engines made identically as expected before
  judging the row divergent. What krikri owns is pinned in-process by
  `test/integration/kernel_blacklist_test.cr`: the created file's creation mode is Python's
  `open(path, "a")` 0666 masked by the process umask (0644 under the reference
  images' 022, 0664 under 002 - Crystal's `File.touch` used to pin 0644 and drop the umask's
  group-write bit, the one real krikri gap this case exposed; a `--umask 022,002` run of the
  reference containers now reports the same `f 0 0 644 0` / `f 0 0 664 0` line for both engines) and
  the unchanged register surface under `--check`.

- **A parallel `gather_facts:` leaves an async job file, in check mode too, whose name and bytes two
  hosts can never share (kpg gather_facts cases, issues #1808 and #1809,
  `state:9b6901ec1080`/`check-mode:d1557ebab536`).** Ansible's gather_facts action runs its fact
  module under `async_wrapper` whenever `parallel:` (or the `ansible_facts_parallel` var) is truthy,
  and the wrapper's finished job file under `~/.ansible_async` is never removed - the action polls
  it with `async_status` *status* mode, and only `mode: cleanup` unlinks. The wrapper writes it
  under `--check` as well (live-verified on ansible-core 2.21.6 with a minimal `connection: local`
  playbook and an `ANSIBLE_ASYNC_DIR` of its own: a `parallel: true` gather adds one 0644
  `<jid>.<pid>` file with and without `--check`, `parallel: false` adds none). krikri leaves the same
  artifact (0644, named by the jid the rejected-argument form reports; pinned in-process by
  `test/unit/gather_facts_async_job_file_test.cr` and
  `test/integration/gather_facts_parallel_validation_test.cr`, replayed end to end by the
  `1808-gather-facts-parallel-job-file` corpus case), so neither mode's delta is one-sided any more,
  but the state line itself can never match: the name is `j<random>.<pid>` (async_wrapper appends
  the pid of the process it forked) and the payload is the host's own fact dict, which the two
  separately provisioned reference hosts never share. The generator's `--control` run of real
  `ansible-playbook` on both hosts leaves two such files itself (different names, 9195 and 9198
  bytes, different hashes) and reports the same `state:9b6901ec1080` signature, in check and real
  mode alike. The oracle needs to prune each home's async dir (`~/.ansible_async`, engine
  control-side state like the `~/.ansible` staging root already pruned - the same gap the issue
  #1804 entry records) before judging a state or check-mode delta.

- **A Subversion working copy's `.svn/wc.db` records the fixture repository's random UUID, so its
  hash can never match across the kpg reference images (kpg subversion case, issue #1802).** The
  fixtures run `svnadmin create /opt/kpg-fixtures/svnrepo` during seeding, in EACH reference image
  separately, and every `svnadmin create` draws a fresh random UUID; the client writes that UUID
  into the working copy's sqlite database (`REPOSITORY.uuid`), so the same checkout leaves
  different bytes on the two hosts. Everything else in the issue's state delta already matches:
  the `file added` lines for `.svn/`, `/root/.subversion` and its `auth/` dirs, their modes and
  sizes, and the `entries`/`format`/`wc.db-journal` hashes. Verified on the cached reference
  images: krikri reproduces real ansible's wc.db hash in either image - `263172e2...` checking out
  the real image's repository, `0d45ed5e...` the krikri image's, which are exactly the issue's two
  hashes - and those two databases differ in nothing but the UUID string (a second checkout of one
  repository, seconds later, is byte-identical again). So no krikri change can match it: the oracle
  needs to mask the 64-hex digest of a hash line whose path ends in `/.svn/wc.db`, keeping the path
  and the `file` line (type/uid/gid/mode/size) so a wrong mode or size still shows; a divergence in
  what the checkout wrote inside wc.db itself stays invisible to the oracle and needs the task's
  output or a hand check. What krikri owns - the command sequence that decides those bytes - is
  pinned in-process by `test/integration/subversion_param_coverage_test.cr`: a fresh dest gets
  real's single `svn checkout` plus the reporting `svn info` and no state-rewriting
  `status`/`switch`/`update`, and an existing working copy gets real's status/switch/update
  sequence even when it is already at the target revision.

- **apt's live progress meter differs between any two runs (`ddilts.change_password` issue #1728,
  `crivetimihai.bootstrap` issue #1789).** In the ddilts round the role's first task is
  `raw: test -e /usr/bin/python || (apt -y update && apt install -y python-minimal)`.
  raw runs under `ssh -tt`'s pty, so `apt` paints its ANSI-coloured status
  meter, rewriting one line with `\r` on every tick (`0% [Working]`, `0% [Waiting for headers]`,
  `Reading package lists... N%`), and both the number of ticks and their percentages follow the
  target's network timing and load. The two engines run in their own containers at the same moment,
  so one can starve while the other does not: the issue's cold block was 16573 B on krikri against
  real's 12151 B, almost all of it extra status chunks (repeated both in `stdout` and in its
  `stdout_lines` entries) - one 59-chunk repaint burst while the krikri container's fetch ran at 183
  kB/s against real's 1017 kB/s, both moving the same 6005 kB. Run back to back on the same seeded
  package index (both ~5 s, sequential) krikri returns the same payload keys, `rc`, `msg`, `changed`,
  the `Shared connection ... closed.` stderr and every non-progress stdout line as real Ansible,
  differing only in those repaint chunks - and repeating one engine's own run differs in the same
  class (a repeated real Ansible cold run swapped a `[Waiting for headers] [Waiting for headers]`
  chunk for a single one). Not a krikri gap: `krikri-role-tester`'s `Compare::MASKS` needs a mask for
  apt's progress-meter chunks (and its `Fetched ... in Ns` line), anchored on the `\r`-separated
  status shapes rather than just the percentages. The task's in-process transcript - which is what
  the real host's pty is emulating - is pinned by the corpus case
  `test/fixtures/divergence/1728-ddilts-change-password-raw-apt/`; krikri's own half of this, giving
  a remote run ssh's real `-tt` pty and forwarding its bytes untouched, is what
  `test/integration/raw_direct_dispatch_test.cr` pins (the pty primitives the script/shell paths
  still use live in `test/unit/task_executor_raw_pty_shape_test.cr`). That case also exposed a local-connection
  divergence this issue fixed: the spawned plugins manufactured a controlling terminal for a local
  run, where real keeps only the terminal ansible-playbook itself inherited, so `sudo`'s password
  prompt blocked forever instead of failing - `test/unit/controlling_tty_test.cr` pins both sides.
  The same meter arrives uncoloured when the target pty has no terminfo for colour:
  `crivetimihai.bootstrap`'s only task is the role's `raw:` block (issue #1789) running
  `apt-get update && apt-get install -y python sudo bash ca-certificates systemd-sysv` on noble,
  which exits 100 (`Package 'python' has no installation candidate`) after painting plain-CRLF
  `0% [Working]` / `0% [Waiting for headers]` / `Reading package lists... N%` repaints. Real
  Ansible's own cold and warm runs of it disagree in exactly those chunks - cold downloaded
  noble-updates' InRelease plus its two Packages files (`Get:3/5/6`, `Fetched 4153 kB in 2s` at
  2199 kB/s there against krikri's 1803 kB/s), warm found all four already current (`Hit:1..4`)
  with no fetch and no `Fetched ...` line at all, and their own repaint frames differ - while the
  two engines' payloads agree everywhere else: the seven keys, the same `Hit:`/`Get:` index lines
  and byte counts, `rc: 100`, `msg` "non-zero return code", `changed: true`, the
  `Shared connection ... closed.` stderr and the whole `Package python is not available ...`
  through `E: Package 'python' has no installation candidate` tail; with the
  repaint chunks set aside, the round's warm pair matched token for token and the cold pair only
  differed in one composite repaint (`63% [5 Packages store 0 B] [Waiting for headers]`). Not a
  krikri gap: the harness mask needs to cover this uncoloured shape too. What krikri owns is
  pinned in-process by the #1728 case above: a pty is really allocated, the pty's TERM is
  forwarded (so no colour is invented either), its bytes reach `stdout` untouched and
  `AnsibleSplitlines` derives the `\r`-aware `stdout_lines` both engines print - that derivation
  is also pinned against this issue's own captured payload in
  `test/unit/ansible_splitlines_test.cr`.

- **dnf's own repo-metadata line differs between any two runs (`basecomponent.docker`, issue #1762).**
  The role's `install docker packages` task is a `shell: yum  install -y --setopt=obsoletes=0
  docker-ce-17.03.* ...` (double space included) which exits 1 on a Rocky host because those packages
  no longer exist in the repo. Both engines report that failure identically - the full command-module
  shape (`cmd` verbatim, `changed: true`, `rc: 1`, `msg` "The command exited with a non-zero return
  code.", the command's own `stderr`/`stderr_lines` and `stdout`/`stdout_lines`) - but that command's
  own stdout opens with dnf's metadata line: `Docker Repository     <N> kB/s |  15 kB     00:00` on a
  cold run, `Last metadata expiration check: 0:00:<N> ago on <date>` on a warm one. The rate and age
  are dnf's measurement of that host's own fetch, so the two engines' separate hosts - and two runs of
  real Ansible - can never agree on them: the round's own numbers were 41 vs 38 kB/s cold and
  `0:00:30` vs `0:00:04` warm, with every other byte of the block identical. Not a krikri gap;
  `krikri-role-tester`'s `Compare::MASKS` needs a mask for dnf's transfer-rate and metadata-age stamps.
  `test/unit/command_shell_failure_shape_test.cr` pins the non-zero-exit shape krikri owns (including
  the `exception: "(traceback unavailable)"` field a registered result carries). The replayable half is
  `test/fixtures/divergence/1762-basecomponent-docker-yum-install-failure/`: the role's task against a
  fixed `bin/yum` stand-in. Recording it also needed the corpus to mask a command result's own
  `start`/`end`/`delta` values as `<TIME>`, the same three fields the round harness masks; no earlier
  case printed a command result, so those values had never been compared.

- **Real ansible's own `ansible_interfaces` order changes on every run, so a check-mode template that
  iterates it cannot match (`arillso.motd`, issue #2353).** The role's `Ubuntu : configure motd` loop
  renders `03-sysinfo.j2` - which walks `ansible_interfaces` and emits one block per interface - into
  a file its own warm run already wrote. Real ansible's list is not `/sys/class/net`'s readdir order:
  it comes out of its fact pipeline in a hash-ordered (PYTHONHASHSEED-dependent) order, so the render
  differs from the previous run's whenever that order flips, and ansible's own check run then reports
  `changed` where krikri's stable order reports `ok`. Measured on ansible-core 2.21.6 with a
  `connection: local` playbook: eight `--check` runs of that task against one unchanged destination
  printed `changed: [localhost] => (item=03-sysinfo)` once and `ok` seven times, a `debug:` task
  printing `ansible_interfaces` on the same host printed both `["lo", "wlo1"]` and `["wlo1", "lo"]`
  across runs, and `PYTHONHASHSEED=<n>` fixed each seed's order deterministically (1 and 3 put
  `wlo1` first, 2 and 4 `lo`). Not a krikri gap: krikri lists `/sys/class/net` in its raw readdir
  order (issue #2097), which is stable, so it reports that task `ok` on every run - no engine can
  match a per-process coin flip, and a krikri that randomised too would only trade one stable answer
  for another random one. The #2097 case's NOTES read real ansible's order as `glob.glob`'s raw
  readdir order; the seed experiment above shows it is a hash-set order, so krikri's readdir listing
  can only ever coincide with real ansible by chance. The round harness needs to mask that task's
  per-item verdict (or drop the row) before a `template:` source that iterates `ansible_interfaces`
  can be trusted in check mode.

### Everything else

- **`ansible-playbook`'s CLI flag surface is fully covered by name, and all but one flag is
  behavioral.** `--help` lists every flag ansible-core 2.21.6 does, including its own long
  aliases (`--inventory-file`, `--vault-pass-file`).
  * `-M`/`--module-path` is accepted and ignored, a scope cut rather than an oversight: real searches
    those directories for PYTHON modules while every module here is a compiled binary, and faking it
    would silently look for a same-named compiled binary in a directory of `.py` files this can never
    execute. It stays inert even now that `--plugin-path`/`KRIKRI_PLUGIN_PATH` exist (issue #1755):
    those load external compiled/scripted plugins in krikri's own protocol, which is a deliberately
    different mechanism from a Python module search path, and reusing the flag would give one spelling
    two incompatible meanings.
  * `--scp-extra-args` extends the scp command lines in `SSHManager#upload_file`/`#download_file`,
    alongside `--ssh-common-args` (which real applies to scp as well - only `--ssh-extra-args` is
    ssh-only). `PluginManager` pushes plugin binaries in-process through
    `openrsync-crystal-core`/`openrsync-crystal-ssh` (no local `rsync` binary) and falls back to scp
    when the target has no remote `rsync --server` or the in-process transfer fails.
  * `--sftp-extra-args` is accepted and inert (nothing here ever invokes `sftp`). `--flush-cache` is
    behavioral in both CLIs: it deletes the implicit `localhost` entry explicitly (that name is not
    in the inventory host map) and then every inventory host's persisted fact-cache entry, before the
    playbook is loaded (so `--list-hosts`/`--syntax-check` flush too) or the ad-hoc pattern is
    matched, mirroring real's `CLI._flush_cache`.
  * Short forms match Ansible: `-C` is `--check`, `-D` is `--diff`, `-c` is `--connection`.
    **`-c` previously meant `--check` in this engine and no longer does**, a deliberate breaking change
    so a copied command line behaves the same here. `-d` is kept as an extra alias for `--diff`.
- Cloud provider modules: only a narrow AWS/EC2 slice is implemented - `amazon.aws` `ec2_instance`,
  `ec2_key`, `ec2_security_group`, `ec2_ami_info`, `ec2_vpc_net_info`, `ec2_vpc_subnet_info`,
  `ec2_metadata_facts` and `iam_user_info` (a hand-built SigV4 API client, `plugin_helpers/ec2_api.cr`;
  none can be exercised against a real account by the test rounds, see below) - plus the `aws_ec2`
  inventory plugin. Everything else (`community.aws`, other `amazon.aws` modules, `azure_rm_*`,
  `google.cloud`, `openstack.cloud`, `community.vmware`) is not implemented and not planned: each
  needs a real per-provider API client with request signing/auth, not "another module that shells
  out to a CLI tool". Revisit only if a specific need justifies it.
- YAML-defined inventory plugins (`plugin:` sources): `host_list`, `ini`, `yaml`, `constructed` and
  `amazon.aws.aws_ec2` are implemented via `src/krikri/inventory_plugins.cr`; aws_ec2 talks to the real
  EC2 API with SigV4 through the `krikri-aws-signer` shard, credentials from the standard `AWS_*`
  environment variables. Deliberate approximations: default `hostnames` order is `ip-address`,
  `private-ip-address`, `instance-id`; constructed `filters` are AND-combined `key=value` / bare-key /
  `*` / `!`-negation entries, not Ansible's richer condition syntax; keyed_groups with a dict value make
  one group per key; a non-empty group-name prefix defeats `leading_separator: false`. Custom Python
  inventory plugins (`inventory_plugins/<name>.py` next to the playbook, or in
  `ANSIBLE_INVENTORY_PLUGINS`) are NOT reimplemented: `src/krikri/python_inventory_runner.cr` runs the
  user's own plugin file under the controller's `python3` and reads back the hosts, groups and vars it
  populated, the same delegation the custom lookup/filter runners use. Collection inventory plugins
  (azure, gcp, openstack, ...) are unimplemented and follow the cloud modules' rule.
- More of the same "genuinely unimplemented plugin, referenced only in a task this platform never
  actually reaches" class - same root cause each time (this engine's eager parse-time module check
  counts a reference regardless of a gating `when:`, matching real, but the local comparison side has
  the collection installed and never hits the check):
  `community.general.clustering.consul.consul_acl` (`mrlesmithjr.consul` - also showing the "WHICH
  TASKS RUN differs" side: Ansible refuses at parse time with zero tasks run, this engine runs the whole
  play first before the same rc=4 - covered by the role-private-custom-modules entry above).
- The legacy free-form `action: "<templated module name> key=val ..."` syntax is implemented (free-form
  string, its `{module: ..., args: {...}}` dict form, and a runtime-templated module name via
  `TaskExecutor#resolve_templated_action`); `weareinteractive.users_oh_my_zsh`'s shape is covered by
  the parser's `ACTION_DIRECTIVE_KEYS` branch (`playbook_parser/task_parsing.cr`).
- `docker_*`'s `api_version:` pin - not implemented, not planned: `krikri-docker` (the project's
  fork of `docr`) sends unversioned endpoint URLs throughout, and they negotiate fine against current
  Docker/Podman. The value is still VALIDATED at client construction the way real's vendored SDK does
  (an unparseable or below-minimum version fails the task with real's own message), since that decides
  whether the task runs at all. The client does cache the daemon's negotiated version (one `/version`
  round trip per client) so a failure message can quote the SDK's versioned URL; sending version
  prefixes on the requests themselves would now be a small change, and is only worth doing if a round
  shows a version-dependent divergence.
- `containers.podman.podman_container` (issue #1156, full port issue #3148) - the full module is
  ported from containers.podman 1.17.0: argument validation, main()'s present/created-without-image
  check, the `get_bin_path(executable, required=True)` probe, image pull and the whole state machine
  (absent/present/started/stopped/created/quadlet), the PodmanModuleParams argv builder,
  PodmanContainerDiff idempotency/`--diff`, generate_systemd/delete_systemd and the ContainerQuadlet
  writer - pinned byte-for-byte by the 3148 divergence-corpus cases through a fake podman stub.
- `community.general.zypper` (issue #1850) - probe-only port (podman_container is no longer one):
  the AnsibleModule argument validation and main()'s `get_bin_path("zypper", required=True)`
  probe, plus the branches that decide whether that probe runs. A host without zypper now fails the
  task with real's `Failed to find required executable "zypper" in paths: ...` instead of the
  graceful skip + engine-limit exit 4. The pre-probe surface lives in
  `PluginHelpers::ZypperPackage` and is shared with `plugins/package.cr`'s zypper dispatch (issue
  #3214); it is pinned to community.general 12.5.0's argument_spec (no `install_recommends` and no
  mutually-exclusive argspec group - both are 13.4+ additions, so `install_recommends` is rejected
  as unsupported). Everything after a successful probe is unported (the package/
  pattern/patch/product state machine and its XML result shapes), so on a host WITH zypper krikri
  answers a plain ok where real reports the real work - revisit if a round lands on a SUSE host.
- `community.general.osx_defaults` (issue #2238) - probe-only port, the same shape: the AnsibleModule
  argument validation (including its `required_if` for `value:` under `state: present`) and
  `OSXDefaults.__init__`'s `get_bin_path("defaults", opt_dirs=path)` probe, plus the `plutil` probe that
  follows it for `type: dict`. A host without the macOS `defaults` binary now fails the task with the
  module's own `Unable to locate defaults executable.` and drops the host, instead of the graceful skip
  that let a macOS-only role's remaining ~60 tasks run under engine-limit exit 4. Everything after a
  successful probe is unported (the `defaults`/`plutil` reads and writes behind every state, array_add
  and dict_mode), so on a macOS host krikri answers a plain ok where real reports the real work -
  revisit if a round ever targets macOS.
- `community.general.pacman`, `community.general.pkgng` - not implemented. Pointless on the
  Ubuntu/RHEL-family targets this engine supports. The generated-playbook (kpg) discovery corpus
  still draws them into its per-module rotation, so their `<module>-chaos` playbooks diverge by
  construction: real ansible-playbook runs the module (and, on a host without the Arch/FreeBSD
  tooling behind it, fails the task and drops the host) where krikri takes the unavailable-module
  skip and keeps going, which shows up as `state`/`check-mode` rows. Not a gap to close and not a
  reason to widen the rotation's scope; revisit only if a round ever targets a host family one of
  these managers ships on.
- `meta:` - every action in Ansible's `meta` choices list is supported (`clear_facts`, `flush_handlers`,
  `end_host`, `end_play`, `clear_host_errors`, `noop`, `refresh_inventory`, `end_batch`, `end_role`,
  `reset_connection`), each matched to Ansible's observed behavior. Non-obvious ones: `end_play` and
  `clear_host_errors` are genuinely GLOBAL (every currently-active / every-failed host, even one whose
  `when:` skipped the meta task), while `end_host` is per-host only; `clear_host_errors` exempts a host
  from later plays and from the run's exit code but does NOT resume it in the CURRENT play;
  `refresh_inventory` re-reads a dynamic script's output in place but does NOT add newly-discovered
  hosts to the CURRENT play's host loop, only a LATER play's.
- `config`/`inventory_hostnames` lookups are implemented; `inventory_hostnames` needed no inventory
  plumbing - Ansible's plugin builds its throwaway InventoryManager purely from `variables['groups']` and
  runs the standard host-pattern machinery over THAT (`ExpressionEvaluator#lookup_inventory_hostnames`,
  spec in `inventory_hostnames_lookup_spec.cr`); `groups` also gained its missing `ungrouped` key.
  Known shared limitation: a wantlist/query list result renders `["a","b"]` in debug msg where real
  prints Python's `['a', 'b']` repr.
- `win_*` filters - Windows-only, irrelevant to this project's targets.
- `community.crypto`'s remaining modules. Implemented: `openssl_dhparam`, `openssh_keypair`,
  `openssl_privatekey`, `openssl_csr`, `openssl_pkcs12` (`action: export`/`parse`), `x509_certificate`
  (providers `selfsigned` and `ownca`) and the info/read-only half (`openssl_privatekey_info`,
  `x509_certificate_info`, `openssl_csr_info`, `openssl_publickey`, `openssl_publickey_info`,
  `get_certificate`) - what the role corpus touching this collection calls. Built on the `openssl` CLI
  rather than the `dirless/x509-crystal` shard, which has no CSR-based issuance. Still unimplemented,
  none seen in a role yet: `luks_device`, the `acme`/`entrust` providers, `openssl_pkcs12` export's
  `encryption_level: compatibility2022`, and the CRL/revocation family - all fail with a clear "not
  supported" message.
- `community.general.vdo` - unimplemented; untestable so far, no real role sets a non-empty
  `vdo_devices`.
- `gluster.gluster.gluster_volume` - unimplemented; causes a cosmetic parse-time task-drop vs. Ansible's
  "skipping" recap line, not a runtime crash.
- `community.general.homebrew_tap` - unimplemented; the module behind `homebrew_tap:` (and the
  bare spelling under community.general's prefix strip). `homebrew`/`homebrew_cask` themselves are
  ported (`plugins/homebrew.cr`, `plugins/homebrew_cask.cr`) and registered under both their
  `ansible.builtin.` and `community.general.` spellings (issue #2472). Everything past the brew
  lookup needs a real macOS/linuxbrew host, so the linuxbrew roles still diverge there by design
  (Homebrew's x86_64 build needs an SSSE3 CPU).
- `community.general.portage` - unimplemented; Gentoo-only, and this engine targets Ubuntu and the
  RHEL family. `fgierlinger.docker` is the role that calls it (issue #1359), and the divergence is
  the documented skip: krikri drops both `portage:` tasks and runs on to the role's `service:` task,
  while real Ansible executes the module, whose own source respawns itself under a hard-coded
  `/usr/bin/python` when the Gentoo python bindings are absent, so it fatals with `[Errno 2] No such
  file or directory: '/usr/bin/python'` on a non-Gentoo host. The unimplemented module keeps the run
  at rc 4 (`unavailable_module_report_test.cr` pins that a later failing task does not downgrade it
  to 2), which is what the role tester reads as COMMUNITY_MODULE_MISSING.
- `ansible.posix.firewalld` - `zone:` defaults to the system default zone (`firewall-offline-cmd
  --get-default-zone`) and Ansible's `permanent`/`immediate`/`offline` validation is matched to Ansible's observed behavior, so
  `offline: true, permanent: true` isn't required explicitly. A running firewalld daemon (auto-detected
  via `firewall-cmd --state`) plus a requested or defaulted `immediate:` change is serviced through
  `firewall-cmd` (the D-Bus client CLI), and a `target:` operation in the immediate context fails with
  the Ansible module's "Zone operations must be permanent..." rather than being silently serviced offline.
  Still unimplemented: bare defaults against a host with no firewalld daemon.

## Plugin key-order probe coverage

`PluginResult#key_order` (or an omit-`changed` wire) pins a plugin's keys to `ansible-playbook`'s own order. The probes below were captured on 2.19.11 controllers; re-probing each family under the 2.21.6 target is still pending (2.21 did change the registered-result wrapper order, which `src/krikri/result_shape.cr` already reproduces). Probes: `testing/keyorder_probes/kop_*` roles, run via `krikri-role-tester run` with `local:` queue entries and compared by `krikri-role-tester keyorder` (`--values` for values, not just shapes). Add to this list when another module family is probed.

### Verified

- `kop_iptables`, `kop_apt_fail` (rounds 1100100+): `iptables`, `apt` real-mutation/failure shapes.
- `kop_docker_build`, `kop_docker_invalidrepo` (rounds 1600100/1800100, 5331000): `docker_image_build` buildx gate, CLI image lookup, both resolve_repository_name refusals (`http://foo`, `registry.example.com-/thing`), on a real docker.io 26.1.3 + buildx host, byte-identical cold and warm. The refusals escape the module body uncaught and register as `msg: "Task failed: Module failed: <raw text>"` with keys failed/changed/exception/msg.
- Docker plugins: API failures, container start failures, daemon-unreachable wording (SDK and CLI modules) and `docker_network` `ipam_config` verified against community.docker 5.2.1 on a podman socket. TCP-unreachable wording is a deliberate limit (see above).

### Not a gap to close

- `homebrew_tap`, `ovirt_auth`/`redhat_subscription`/`rhsm_*` (macOS-first, or need a live oVirt engine / Red Hat entitlement; well under 2% of roles).
- `ec2_*`, `iam_user_info`, `nsupdate` (need an external account neither engine can reach).
- Host noise (apt/dnf output text, per-host keys/UUIDs, snap revisions, mount/systemd dependency ordering) is not a krikri difference.

---

For the fixed-bug history (150+ rounds of real-host benchmarking against production
Ansible roles), see `git log`.
