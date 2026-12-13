# #2697 - min/max on an empty sequence returned undefined instead of failing

- Issue: https://github.com/weirdbricks/krikri/issues/2697
- Confirmed against ansible-core 2.21.6 (localhost, local connection)

## What diverged

krikri-jinja's `min`/`max` filters fell back to a bare undefined when the
sequence was empty. With Ansible's strict undefined that lost Jinja's own
reason, so the task-arg failure either rendered the literal `undefined` or
named a generic miss, where real fails with:

    No aggregated item, sequence was empty.

`first`/`last` had the same bare-undefined fallback in the engine; krikri's
hand-rolled fallback happened to special-case them, but any engine-level
consumer (and the `.j2` path) still got the wrong message. Jinja's reasons,
verified empirically against Jinja2 3.1.6 with StrictUndefined and against
ansible-core 2.21.6, are:

- `min`/`max` -> `No aggregated item, sequence was empty.`
- `first` -> `No first item, sequence was empty.`
- `last` -> `No last item, sequence was empty.`

## Case

One playbook covers the task-argument shape (`debug` and `set_fact`) and the
`.j2` template shape (`template:`), each failure ignored so all four tasks
appear in the single real transcript.

`expected.out` is real ansible-core 2.21.6's transcript, captured with
`bin/krikri-capture-case test/fixtures/divergence/2697-min-max-empty-sequence`,
never from krikri's own output.
