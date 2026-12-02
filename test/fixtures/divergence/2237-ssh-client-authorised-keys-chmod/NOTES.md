# #2237 - thomaslorentsen.ssh-client: file mode change on a read-only path

- Issue: https://github.com/weirdbricks/krikri/issues/2237
- Role: `thomaslorentsen.ssh-client` (round `logs___1796226765`)
- Class: output gap (failure message and its result shape)

**What diverged.** The role's `tasks/main.yml` "set permissions for authorised
keys" task runs `file:` with `mode: 0640`, `owner: root`, `group: root`,
`state: file` over `/root/.ssh/authorized_keys`, on a host whose filesystem
turned out to be mounted read-only. Real ansible's
`set_owner_if_different`/`set_group_if_different` only call `os.lchown` when
the current uid/gid differ from the requested ones, and the file was already
`root:root`, so both were skipped; the run then died in `set_mode_if_different`,
whose `os.chmod` `EROFS` is re-raised (basic.py only swallows it for symlinks),
i.e. an UNCAUGHT module exception. The controller therefore prints
`[ERROR]: Task failed: Module failed: [Errno 30] Read-only file system:
b'/root/.ssh/authorized_keys'` and a fatal dump holding only `changed`/`msg`.
krikri chowned unconditionally (no compare), so it failed one step earlier
with `chown failed`, the stat block, and the OSError only in the `[ERROR]`
block.

**Fixture.** The role's task YAML is copied verbatim, only `path:` points at
`/proc/version` - a root-owned regular file every Linux kernel refuses to
`chmod` (`EPERM`), which reproduces both halves in-process and as a non-root
user: the requested `owner`/`group` already match (so real skips the chown),
and the mode change then raises. `/root/.ssh/authorized_keys` itself needs a
read-only filesystem, which no replay host can guarantee. The captured
transcript is the same crash shape, so the errno/kernel text difference
(`EPERM` here, `EROFS` in the original round) does not change what is pinned.
