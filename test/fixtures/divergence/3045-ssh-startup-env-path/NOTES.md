# 3045 - SSH daemon must not keep a stale shell-startup PATH

- Issue: https://github.com/weirdbricks/krikri/issues/3045
- Role: `apolloclark.nano_highlighting` (Rocky, become root, SSH)
- Task: `Install more robust Nano syntax highlighting` (`ansible.builtin.git`)

**What diverged.** The role first overwrites `/root/.bashrc` (removing Rocky's
default prefix that adds `$HOME/.local/bin:$HOME/bin` to PATH) and then runs the
git task. Real ansible starts a fresh SSH login shell per task, so the git
module sees the current startup files and reports
`/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin`. krikri's persistent
daemon and batch script kept the environment snapshot from before the copy, so
`get_bin_path`'s failure payload still listed `/root/.local/bin:/root/bin:...`.

**Fixture.** The failing task is copied verbatim from the role and adapted to
`ansible_connection=local` (the round's SSH-only daemon environment cannot be
replayed in-process; the daemon/batch startup-file invalidation is pinned in
`test/unit/plugin_daemon_test.cr` and `test/unit/batch_script_test.cr`).
`env.txt` removes git from PATH, reproducing the round host's missing `git`;
`expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`.
