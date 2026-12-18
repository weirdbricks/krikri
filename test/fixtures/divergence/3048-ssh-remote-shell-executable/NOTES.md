# 3048 - SSH remote commands must use ansible's /bin/sh shell executable

- Issue: https://github.com/weirdbricks/krikri/issues/3048
- Role: `apolloclark.nano_highlighting` (Rocky, become root, SSH)
- Task: `Install more robust Nano syntax highlighting` (`ansible.builtin.git`)

**What diverged.** On a Rocky target the role first overwrites `/root/.bashrc`
and then runs the git task. Real ansible wraps every SSH low-level command in
the connection's shell executable, defaulting to `/bin/sh`; krikri hardcoded
`/bin/bash -c` and `bash -s` and launched its persistent daemon through that
bash session, so Rocky's default login-profile PATH (`/root/.local/bin:/root/bin:...`)
was retained by the daemon and quoted in `get_bin_path`'s failure payload.

**Fixture.** The failing task is copied verbatim from the role and adapted to
`ansible_connection=local` (the round's SSH-only daemon environment cannot run
in-process). `env.txt` removes git from PATH, reproducing the round host's
missing `git`; `expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`.
