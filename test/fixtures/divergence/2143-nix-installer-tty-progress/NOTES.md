# #2143 - ableton.nix: the nix installer's per-store-path dots need a tty on fd 0

- Issue: https://github.com/weirdbricks/krikri/issues/2143
- Role: `ableton.nix` (rocky), round `round29935271` (commit 942f2ad81)
- Class: output gap (a program's own `[ -t 0 ]` branch picked the other path)

**What diverged.** `Run installer script` runs `https://nixos.org/nix/install`,
whose unpacked `install` prints `copying Nix to /nix/store` and then one dot per
store path **only when stdin is a terminal** (nix 2.36.0's tarball script:
`if [ -t 0 ]; then printf "." >&2; fi`). Real's capture carried the 63 dots,
krikri's only the three literal ones from the `printf` prefix - the rest of the
task result matched byte for byte.

**Why.** ansible-core's ssh connection plugin adds `-tt` (its `use_tty` option)
to every command that sends no stdin, so the remote module process holds the
ssh session's pty on fd 0; `AnsibleModule.run_command` passes `stdin=None` when
the task gives no `stdin:` (it only switches to `subprocess.PIPE` for `data:`),
so the spawned child inherits that pty and `[ -t 0 ]` is true. krikri's
transport deliberately never asks ssh for a tty (it would corrupt the JSON
result protocol) and handed every remote command child `/dev/null` instead, so
the installer took its non-tty path. `ControllingTty` already manufactures a
pty on the target for remote dispatches (issue #1728/#490's machinery); the
command plugin now passes that pty's slave as the child's stdin, with VMIN=0 so
a read returns EOF at once, exactly like ssh's already-closed controller stdin.
(Issue #2490 later corrected that second half: the slave keeps the pty defaults
- canonical, VMIN=1 - because sshd's pty does, so a read there waits for input
instead of seeing EOF.)

**Fixture.** The role's failing task, kept in a trimmed `roles/ableton.nix` so
the transcript still pins the same `Origin:` block, adapted to run on the
harness's local host: `become`/`become_user` are dropped (the corpus never runs
as root, and root would also add the installer's own "installing Nix as root is
not supported" line), and the role's `nix_script_dir` points at the case's copy
of the script instead of the download destination. `install_nix.sh` is the tty
sensitive half of the tarball's own `install` script (progress loop plus the
`nix-env` failure wording it ends on), so the case neither downloads 27 MB nor
writes `/nix`.

**Caveat.** This in-process recording cannot discriminate the fix: with
`ansible_connection=local`, ansible-core's local connection plugin runs the
module with `stdin=subprocess.PIPE` (its `local.py`), so neither engine's child
sees a terminal and both transcripts are the same "no dots" shape. The fd 0
contract itself is pinned in `test/unit/controlling_tty_test.cr` ("gives a
remote command: child a tty on stdin whose reads see EOF"), and the round's
`cold_ansible.out` (63 dots) against `cold_krikri.out` (3) is the live
evidence.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.
