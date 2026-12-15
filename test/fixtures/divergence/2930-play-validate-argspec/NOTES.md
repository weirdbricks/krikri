# #2930 - a play-level validate_argspec: was accepted and ignored

- Issue: https://github.com/weirdbricks/krikri/issues/2930
- Class: behaviour (task run/skip, recap counters)

**What diverged.** A play with `validate_argspec: min` and a
`playbook.meta.yml` beside the playbook built an implicit
`Validating arguments against arg spec min` task before the play's own
tasks, so real ran two tasks and recapped `ok=2`. krikri never read the
play keyword, found no meta file and ran only the `debug` task (`ok=1`).
A missing meta file must instead abort the play at load/post-validation
with rc=4.

**Why.** ansible-core's PlayIterator appends a synthetic
`ansible.builtin.validate_argument_spec` task to the setup block from
`Play.validate_argspec`, which Play.post_validate resolves against the
playbook's `<playbook>.meta.yml/.yaml/.json/.meta` file. krikri listed
`validate_argspec` as an accepted play keyword but never read it.
