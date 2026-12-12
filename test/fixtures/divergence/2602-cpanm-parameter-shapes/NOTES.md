# #2602 - cpanm: `pkg` alias, present-but-empty params and the module's crashes

- Issue: https://github.com/weirdbricks/krikri/issues/2602
- Class: structured output (three parameter-plumbing shapes)

**What diverged**, each with its own first task in `playbook.yml`:

- `pkg:` is a documented alias of `name:`. AnsibleModule resolves aliases
  before the module body, so the alias spelling drives the command AND
  the registered `name`; krikri ignored it and failed required_one_of with
  "one of the following is required: name, from_path".
- required_one_of counts a PRESENT key (`parameters[name] is None` is the
  test), so `name: ''` is a value cpanm is asked to install at all (`cpanm
  ''`), and `from_path: ''` is a spec that is present but None. krikri
  folded both to "missing" and never ran cpanm.
- the same None spec reaches `sanitize_pkg_spec_version` once a `version:`
  is given, and its `.endswith` call crashes the module: real reports
  `{"msg": "Module failed with exception: 'NoneType' object has no
  attribute 'endswith'", ...}`. An empty `version: ''` crashes the other
  branch (`version[0]`): `Module failed with exception: string index out
  of range`.
- the empty `from_path:` with no version is `as_list(None)` - the spec
  element is dropped from the argv entirely, while an empty `name:` stays
  as `cpanm ''`.

`pathbin/cpanm` is a stand-in whose `--version` answers in the shape the
module's regex expects, whose install of `Alias::Module` succeeds (so the
alias task's registered `name` is pinned as a result, not a failure), and
whose other invocations print their argv and fail - that is what makes
the empty/dropped spec visible.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6 + community.general 13.5.1 (this module's parameter
plumbing is identical in 12.5.0; `inventory.ini` pins the interpreter on a
`[local]` host because the module executes).
