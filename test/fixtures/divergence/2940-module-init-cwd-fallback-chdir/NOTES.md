# Issue #2940 - philnewm.podman_rootless_user (rocky), round29955629

Issue: https://github.com/weirdbricks/krikri/issues/2940

The role's `Migrate rootless Podman namespace` task
(`roles/philnewm.podman_rootless_user/tasks/migrate_rootless_namespace.yml:22`,
`podman system migrate` under `become_user: podman`) is `changed` on real
ansible and `fatal` (rc 125) on krikri cold; warm then diverges on every
subordinate-id task because krikri's cold run died before writing
`/etc/subgid`.

Root cause (one, not per-task): real's `AnsibleModule.__init__` ends with
`_set_cwd()`, which checks `os.access(os.getcwd(), F_OK|R_OK)` and, when the
module inherited a cwd its own user cannot read, moves into the first
readable of `[self.tmpdir, $HOME, tempfile.gettempdir()]` - a fresh
`ansible-moduletmp-<time>-<rand>` dir under the become user's `~/.ansible/tmp`.
krikri only reproduced the *warning* that `tmpdir` emits when it has to create
`remote_tmp` (issue #251), never the move, so every process a module spawned
kept running in the unreadable login dir. Podman's rootless reexec saves its
cwd before entering the userns and `chdir()`s back to it after `setresuid`,
which fails with EACCES on `/root`, and podman exits 125
(`cannot find UID/GID for user podman` in the cold run, `cannot chdir to
/root: Permission denied` in the warm one, where `/etc/subgid` already had the
`podman` entry and the subid tasks were no longer the issue).

This case reproduces the missing move in-process, without podman or a second
user: an `ssh` inventory host points `ansible_ssh_executable` at
`cwd-locked-ssh`, which runs every command from a chmod-0300 directory (what a
sudo'd module inherits from a mode-0700 login dir). `sh -c 'ls >/dev/null'`
fails in that cwd on krikri (rc 2, `ls: cannot open directory '.': Permission
denied`) and succeeds on real. The second task then exercises the module BODY's
path resolution, which starts from the same moved-into directory: `creates:
marker` is looked up relative to the module's cwd, and the marker lives in one
place only once the body runs where init put it.

`expected.out` is real `ansible-playbook` 2.21.6's transcript, captured with
`bin/krikri-capture-case`.
