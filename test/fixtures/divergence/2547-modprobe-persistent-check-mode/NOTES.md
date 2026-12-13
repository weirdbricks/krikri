# #2547 - community.general.modprobe accepted `persistent:` and then ignored it

- Issue: https://github.com/weirdbricks/krikri/issues/2547
- Class: behaviour (the task verdict, and the /etc/modules-load.d +
  /etc/modprobe.d entries the module leaves behind)

**What diverged.** `persistent: present` (community.general 12.5.0's
modprobe.py) records `<name>` in `/etc/modules-load.d/<name>.conf` and one
`options <name> <key>=<value>` line per `params:` token in
`/etc/modprobe.d/<name>.conf`, and comments both back out for
`persistent: absent`. `load_module_permanent()` sets `changed` for each
entry it would write even under `--check` (the check-mode gate skips the
write, not the verdict). krikri's plugin validated the option's choices
and then never looked at it again, so the task reported `ok` where real
ansible reports `changed` - and a real run left the two files behind on a
host while krikri left nothing.

**Fixture.** The replayed task is check mode (`flags.txt`), where real
writes nothing and only the verdict - `changed` vs `ok` - differs, so the
transcript is reproducible in-process. `state: absent` against a name that
no modules-load.d entry records keeps the state half a no-op, so the
task's only possible change is the persistent one and no kernel state is
needed. `pathbin/modprobe` is a stand-in: modprobe.py resolves the binary
through the module process's PATH before it looks at any state.

The non-check half (both files written, the multi-line comment rewrite
that readlines()+`"\n".join()` produces, and the set comparison of
`params:` tokens) needs a real host's `/etc`, so it is pinned in-process
by `test/integration/modprobe_test.cr`'s "persistent" cases with the two
directories redirected to a scratch path, and listed in
`test/fixtures/divergence/live/cases.txt` for a real-host replay.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.
