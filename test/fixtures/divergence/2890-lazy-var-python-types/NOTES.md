# #2890 - filter inputs keep the Python type a lazy var's JSON form demotes

- Issue: https://github.com/weirdbricks/krikri/issues/2890

Real ansible hands a filter the Python object the template produced. krikri's
variable store is `JSON::Any`, and the whole-span evaluation that renders a
lazy `vars:` value converted a tuple to a list and markupsafe's `Markup` to a
plain str before the reading filter ever ran, so `type_debug` said
`list`/`str` and `| string` printed `['a', 1]` where real prints
`('a', 1)`.

The evaluation now hands the boxed value back alongside the JSON form
(`JinjaRenderer#evaluate_value_typed!`,
`Rerender.whole_span_typed`), and a variable read returns it when the JSON
store could not carry it (`JinjaVarResolver#convert`). Only the top level is
kept: a container's own consumers read its structure, not its Python class.

`to_yaml`/`to_nice_yaml` were also JSON-registered, so a `Markup` reached
yaml.dump as a str; they are native now and refuse a Markup at any nesting
depth with PyYAML's own `('cannot represent an object', Markup('<b>'))`.

Out of scope here, still divergent (tier 3, tracked by the issue): a Markup
piped through a JSON-level string filter such as `trim`/`upper` comes back a
plain str, and `{{ ('<b>' | safe) | string }}` does not print ansible's
`Type 'Markup' is unsupported in variable storage` warning.

`expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`; krikri output is never used as the recording.
