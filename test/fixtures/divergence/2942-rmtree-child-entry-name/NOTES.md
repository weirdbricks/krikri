# #2942 - shutil.rmtree's failing entry name follows the target's Python

- Issue: https://github.com/weirdbricks/krikri/issues/2942
- Role: `ryanlelek.sshd` (round round29955600, ubuntu/podman)
- Module: `ansible.builtin.file` (`state: absent` on a directory)
- Class: output gap (the `rmtree failed:` OSError text quotes a different name)

## What diverged

The role's `Remove Root SSH Configuration` task deletes `/root/.ssh`, and the
benchmark harness bind-mounts `authorized_keys` inside it, so the recursive
delete cannot unlink that entry:

```
 real:   rmtree failed: [Errno 16] Device or resource busy: 'authorized_keys'
 krikri: rmtree failed: [Errno 16] Device or resource busy: '/root/.ssh/authorized_keys'
```

## Why

Ansible's `file.py` prints `str(e)` from `shutil.rmtree`. CPython deletes
children relative to a directory descriptor, and the filename in that OSError
moved in 3.13:

- **3.12** (ubuntu 24.04's `/usr/bin/python3`, the round's target) passes
  `os.unlink(entry.name, dir_fd=...)`, so the exception names the *bare*
  child: `'authorized_keys'`.
- **3.13** (this box's `/usr/bin/python3`, which captures every corpus
  transcript) catches the re-raised error and rewrites `err.filename` to the
  failing frame's path, so the same unlink reports the *parent* directory:
  `'<WORK>/root/.ssh'`.

krikri quoted Crystal's `FileUtils.rm_r` error path - the whole child path -
which matches neither. `community.general.deploy_helper`'s `state=absent`
prints the same `rmtree failed: <OSError>` text, so both emitters now go
through one renderer, `Krikri::RmtreeErrors`, that picks the shape from the
interpreter the target's module would run under (`ansible_python_interpreter`
first, else interpreter discovery) - the same arbitration `get_url`'s
redirect method already uses.

## Fixture

The failing task is the role's, verbatim except for its path. The round's
`/root/.ssh` cannot be replayed in-process (become/root, and the bind mount
lives only on the benchmark host), so the three preceding tasks build the same
shape inside the scratch tree: an `.ssh` directory whose child
`authorized_keys` cannot be unlinked (a 0555 parent). The failing syscall is
the same `unlink` of the same entry name.

`expected.out` was captured from real ansible-core 2.21.6 (Python 3.13) with
`bin/krikri-capture-case`; the 3.12 shape is pinned by
`test/unit/rmtree_errors_test.cr` and the two plugin specs, whose fake
interpreter selects either version.
