# #2922 - a non-string `name:` is refused at load time, not dropped

- Issue: https://github.com/weirdbricks/krikri/issues/2922
- Modules: `ansible.builtin.debug`
- Class: behaviour (exit code; tier 2 for the `[ERROR]` wording)

**What diverged.** Real validates a task's keyword VALUES by their
declared type. `name:` is an `isa='string'` FieldAttribute, and
`Base.validate` refuses a list or mapping value with an
`AnsibleParserError` - `The field 'name' is supposed to be a string
type, however the incoming data structure is a <class
'..._AnsibleTaggedList'>` - before any play banner, rc=4, its Origin at
the value. krikri read `name:` with `as_s?`, which turns a non-scalar
into "no name", so the task ran with the action's own label (rc=0,
`ok=1`).

**Why.** The parser now applies the same load-time checks real's
`Base.load` does, in its order: `Base._load_tags` ("tags must be
specified as a list", plain AnsibleError, rc=1) while the attributes
load, then `Base.validate`'s `isa='string'` check for `name:` (and a
play's own `name:`/`tags:`), both refusing through
`Krikri::WholeRunLoadRefusal` so a dynamic include cannot degrade them
to a per-task warning.

**Fixture.** The reporter's own playbook, adapted only to run against
localhost; `expected.out` and `exit_code.txt` were captured from real
ansible-core 2.21.6 with `bin/krikri-capture-case`.
