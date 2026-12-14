# #2772 - attribute-miss errors print Crystal repr and sum reports the wrong reason

- Issue: https://github.com/weirdbricks/krikri/issues/2772

**What diverged.** Two attribute-resolution misses named the wrong thing when the
owner was a container.

`map('extract', {'a': 10})` over `[{'a': 1}]` is Ansible's bare
`container[item]` getitem, whose miss becomes Jinja's undefined marker. The
marker's hint is Python's own `"object of type %r has no attribute %r"`, so the
name is the getitem argument's **repr**: real 2.21.6 prints
`object of type 'dict' has no attribute {'a': 1}`. krikri's shared extract
implementation echoed `key.to_s`, which for a container key is Crystal's
JSON::Any inspect form: `object of type 'dict' has no attribute {"a" => JSON::Any(1)}`.

`sum(attribute='n')` resolves each item's attribute through Jinja2's
`make_attrgetter` (getitem per segment) and the reduction consumes the value
immediately, so a miss fails with the marker's hint: real prints
`object of type 'dict' has no attribute 'n'` for `[{'n': 1}, {'m': 2}] | sum(attribute='n')`.
krikri's hand-rolled `sum` looked the attribute up with `item[attr]?` (Crystal's
Hash-only JSON subscript, which raised a Crystal arity error for a list item)
and summed a dict miss as a null, so the task passed with `1`; krikri-jinja's
`sum` added a bare undefined and reported `unsupported operand type(s) for +`.

The join control pins the same class of wording for a non-iterable operand:
Jinja2's `do_join` is `sep.join(map(str, value))`, so real fails
`{{ 5 | join(',') }}` with `The filter plugin 'ansible.builtin.join' failed:
'int' object is not iterable`, while the engine worded it with Crystal's class
name (`Int64 object is not iterable`). A task-argument `{{ }}` already reported
the right text through the hand-rolled filter engine, so the control renders a
template FILE, where the engine's wording surfaced.

**Fixture.** The issue's two task-argument repros verbatim, plus the template
file for the join control. All three tasks `ignore_errors: true` so the
transcript covers every shape.

**Capture note.** On the capturing box `/usr/local/bin/ansible-playbook`
(python 3.13) prints a `CryptographyDeprecationWarning` from
`ansible/_internal/_ssh/_ssh_agent.py` on every start; the warning is
capture-machine noise (krikri has no such import), so `env.txt` pins
`PYTHONWARNINGS=ignore` for both capture and replay. Everything else is real
ansible-core 2.21.6's own transcript.
