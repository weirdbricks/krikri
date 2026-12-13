# #2047 - kpg: `user:` with generate_ssh_key under a home that is a regular file

- Issue: https://github.com/weirdbricks/krikri/issues/2047
- Playbook: `000025-multi-stat-chaos` (krikri-playbook-generator), task
  `User #25.1`
- Class: chaos (Jinja on `t1:groups`, WrongType on `t1:role`) that surfaced a
  plain message divergence: the task result's `msg`, and the `[ERROR]` line
  above it.

**What diverged.** Both engines fail the task (real ansible's
`fatal: ... "rc": 1`), but with different text:

- ansible: `Failed to create /tmp/kpg-work/dest-0444.txt/.ssh: [Errno 20] Not
  a directory: '/tmp/kpg-work/dest-0444.txt/.ssh'`
- krikri: `User kpgbqjx42 home directory does not exist`

**Why.** The task creates the account with `home: /tmp/kpg-work/dest-0444.txt`,
which exists on the round's host as a regular FILE. user.py's
`get_ssh_key_path()` only asks `os.path.exists(info[5])`, so a home that is not
a directory passes; the relative default `ssh_key_file` then becomes
`<home>/.ssh/id_rsa`, and `ssh_key_gen()`'s `os.mkdir` of that `.ssh` path
raises `NotADirectoryError`, which it returns as
`'Failed to create %s: %s' % (ssh_dir, to_native(e))` for `main()`'s
`fail_json(name=, msg=, rc=1)`. krikri's port of `get_ssh_key_path` asked
`test -d` instead of `os.path.exists`, so it failed early with the wrong
message (and, for any home that exists but is not a directory, never reached
the real failure). krikri also echoed `mkdir(1)`'s own stderr when the
directory could not be created, where ansible reports Python's `str(OSError)`.

**Fixture.** The issue's failing task, reduced to its trigger: the register
dump of `User #25.1` with its `groups`/`profile`/`role`/`authorization`/`umask`
arguments dropped (they are the chaos values, unrelated to this failure) and
`ssh_key_file` made absolute under a regular file in the case directory, so the
case never touches a real account's home and needs no root. `name: root` keeps
the recorded `"name"` field account-independent, and no attribute comparison
changes anything on that account, so neither engine runs `usermod`.

The home-is-a-regular-file half of the bug needs a passwd account whose own
home is a file, which requires creating the account as root on a real host;
`test/fixtures/divergence/live/cases.txt` carries that row for a round.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.
