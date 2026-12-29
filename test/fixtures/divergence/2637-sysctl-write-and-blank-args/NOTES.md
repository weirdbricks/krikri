# #2637 - sysctl: file-write semantics and blank-argument validation

- Issue: https://github.com/weirdbricks/krikri/issues/2637
- Module: `ansible.posix.sysctl` (round target ansible.posix 2.1.0,
  ansible-core 2.21.6)
- Class: output gap (task verdict + registered result) and wrong failure
  wording/point

## What the round's row proved, and what it did not

The stats db's only two sysctl rows (`kpg___1794776999` and its `-check`
sibling, playbook `000023-multi-sysctl-chaos.yml`, signature
`f3eb4ec8df18`) share their signature with the round's synchronize-led
playbooks `000007`/`000035`, and `triage_group` files the row under issue
#1306 - the `synchronize` early-failure deprecation attribution, fixed the
same day (`20cd79b7c`). A signature keys the FIRST changed diff line here,
so the row never proved the sysctl task itself was clean.

Re-running the shape on current `main` does not reproduce it: the
generator's own invocation regenerated 12 sysctl playbooks (chaos 40,
2 tasks each) and the podman round compared them in both modes
(28 comparisons, second runs included): **0 divergent**. The row is
consequently misattributed.

## What the review found instead

Two real, still-present parity gaps in `plugins/sysctl.cr`, both
live-verified against ansible-core 2.21.6 + ansible.posix 2.1.0:

1. **The file was written in place.** Real `write_sysctl()` stages the
   rewrite with `tempfile.mkstemp('.conf', '.ansible_m_sysctl_',
   dirname(realpath(sysctl_file)))` and calls `AnsibleModule#atomic_move`,
   so the destination is REPLACED. A read-only `sysctl_file` (the kpg work
   tree's `dest-0444.txt`/`dest-0400.txt` fixtures, which exist precisely
   to compare replace-vs-write-in-place) was rewritten by real and kept
   its mode; krikri opened it for writing and failed the task:

       -changed: [localhost]
       +fatal: ... "Plugin execution failed: Error opening file with mode
       +               'w': '/tmp/.../ro.conf': Permission denied"

   The same in-place write also gave a brand-new file `0644` where real's
   `atomic_move` chmods `0666 & ~umask` (0664 under umask 002), and made a
   `sysctl_file` that is a directory fail at the READ with krikri's own
   "read (<dir>): Is a directory" instead of real's `Could not replace
   '<dir>' with '<dir>/.ansible_m_sysctl_<8>.conf': [Errno 21] Is a
   directory: b'...' -> b'...'`.

2. **The blank checks ran on the parsed value.** sysctl.py's `main()`
   compares the RAW params: `name == ''` / `value == ''` are errors, a
   null `value:` with `state: present` is "value cannot be None" (after
   the raw `value is None` guard), and anything else - including a
   whitespace-only name or value - passes and is stripped by `process()`,
   writing `=1` / `vm.blank=`. krikri tested the stripped value and failed
   the whitespace-only forms with "cannot be blank", and reported the null
   value as "value cannot be blank".

## Corpus fit

The whole shape replays in-process (`reload: false` + `sysctl_set: false`
keep the live kernel untouched; only the case's own `sysctl.conf`
changes). `collections/` + `env.txt` pin ansible.posix 2.1.0, the release the
round resolved and krikri pins - the box's site-packages copy is 2.2.x,
which imports `to_native` from `common.text.converters` and carries none
of the 2.1.x import deprecations this transcript pins.

`expected.out` is real ansible-core 2.21.6's transcript, captured with
`bin/krikri-capture-case test/fixtures/divergence/2637-sysctl-write-and-blank-args`.

The two mkstemp/rename failure paths above cannot be corpus cases: their
messages embed the 8 random characters `tempfile.mkstemp` picks (the kpg
harness masks them, the corpus compares bytes). `test/integration/sysctl_test.cr`
pins those shapes instead.

## Left alone (shared, not sysctl's)

The same review found two engine-wide argument-coercion gaps that any
module with these spellings hits: a null `state:` choice reports
`got: None` where real reports `got: `, and a list `value: [1, 2]` reaches
the module as `1,2` instead of Python's `[1, 2]` str(). Both live in the
shared argspec/param demotion path, not in this plugin, and are reported
on the issue rather than fixed here.
