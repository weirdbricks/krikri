# 3511 - community.general.json_query: jmespath.py error wording

- Issue: https://github.com/weirdbricks/krikri/issues/3511
- Class: output gap (the wording of each failure, and "unknown" for tagged values)

## What diverged

krikri wrapped every type, arity and unknown-function failure in an
`Invalid jmespath expression:` prefix that jmespath.py never prints, named
every type by its plain JSON kind, and let some calls succeed that real
ansible rejects (a wrong argument count).

## What real does

community.general's `json_query` runs `jmespath.search` and wraps the error:

- a `JMESPathError` (type, arity, unknown function) prints
  `JMESPathError in json_query filter plugin:` and then jmespath.py's own
  text, with no `Invalid jmespath expression:` prefix;
- any other exception (the TypeError from `search in subject` on a non-string
  needle) prints `Error in jmespath.search in json_query filter plugin:`.

A value read from playbook or vars data is ansible-tagged, and jmespath.py's
type map does not know the tagged classes, so its type reads `unknown`. A
literal in the expression, or the result of a function, is plain and reads
its JSON type. In a subtype check (sort) or an `in` needle, the message names
the Python class instead: `_AnsibleTaggedInt`, `_AnsibleTaggedFloat`,
`_AnsibleTaggedStr`, `_AnsibleLazyTemplateList`, `_AnsibleLazyTemplateDict`
for tagged values, and `int`, `float`, `str`, `list`, `dict`, `bool`,
`NoneType` for plain ones.

`sort_by` also takes any expression as its list (krikri used the current
node), and `min_by`/`max_by` return the first extreme element on a tie, as
Python's `min`/`max` do.

## Coverage

The playbook's tasks are the probes that matched after the fix. Each is a
failure that `ignore_errors` keeps going past, plus the to_number cases that
already matched, so the transcript shows every message. `expected.out` was
captured from real ansible-core 2.21.6 with `bin/krikri-capture-case`.

## Not covered here

- Parser syntax errors (`foo..`) still print krikri's own wording; jmespath.py
  lists the expected tokens and the column there, which krikri's parser does
  not model.
- An unknown function (`foo(s)`) makes real ansible print a second
  `<<< caused by >>>` block that repeats `Unknown function: foo()` after the
  Origin stanza. The chain rendering that decides this is outside the
  jmespath evaluator, so the case leaves that task out; the unit tests pin
  the message itself.
- A value that real ansible leaves plain after a filter (a `from_json`
  scalar) is treated as tagged, because json_query's input is treated as
  playbook data. A multi-select list whose elements are a mix of literal and
  tagged values is treated as all tagged.
