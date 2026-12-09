# #2484 - `ansible.posix.patch` must run, not be dropped as an unimplemented plugin

- Issue: https://github.com/weirdbricks/krikri/issues/2484
- Role: `juju4.ipsumdump` (2.0.0, pulled in by `juju4.zeek`), rocky, cold and
  warm phases, round `logs___1796823838`.
- Input: the role's own patch file (`files/patch-src-fromdevice.cc`, verbatim)
  and the call it edits in `src/fromdevice.cc`, laid down by the case's own
  `copy:`/`file:` tasks instead of the role's `unarchive:`. The role's `make`
  after it is left out: `ipsumdump` cannot compile in-process, and the
  divergence starts at the patch - the compile failure is its consequence.

**What diverged.** The role's "Focal | patch SIOCGSTAMP for latest kernel
headers" was dropped at parse time as an unimplemented plugin:

```
TASK [juju4.ipsumdump : Focal | patch SIOCGSTAMP for latest kernel headers] ****
skipping: [testhost]
...
Task 'Focal | patch SIOCGSTAMP for latest kernel headers' uses unimplemented plugin: ansible.posix.patch
```

so the source stayed unpatched, the next task's `make` failed with
`'SIOCGSTAMP' was not declared in this scope`, and every later task in
juju4.zeek diverged too (68 blocks on real's side against 26, `rc=2` vs
`rc=4`). Real ansible ran the patch (`changed`) and the build succeeded.

**Fix.** `ansible.posix.patch` is now implemented natively
(`plugins/patch.cr`, ported from the collection's own `patch.py`: the
`--reverse` dry run that decides idempotency, `--forward --batch
--reject-file=-` to apply, `--dry-run` under `--check`, and the module's own
check order and messages), and its action-plugin half - a `remote_src: false`
`src:` looked up in the role's/playbook's `files/` dir and transferred - lives
in `TaskExecutor#stage_patch_src`. That staging call is one shared entry point,
`TaskExecutor#stage_controller_side_src`, which now also carries unarchive:,
script: and assemble: - the three call sites (task, batched task, handler) used
to spell the chain out separately.

`env.txt` turns deprecation warnings off for this case only: loading
ansible.posix's patch action plugin from a pre-2.2.0 collection prints two
deprecation warnings (the round's controller did, on both engines), and which
collection install a replay host finds decides whether they appear at all -
krikri models the pinned snapshot, not the controller's tree. The warnings are
the cosmetic tier; the case pins the task actually running.
