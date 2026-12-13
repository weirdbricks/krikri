# #2596 - a non-list included tasks file fails with real's [ERROR] shape

- Issue: https://github.com/weirdbricks/krikri/issues/2596
- Class: dynamic include load failure (included file not a task list)

**Verified against real ansible-playbook 2.21.6** (capture tool above),
which is what `expected.out` was recorded from.

`_load_included_file` raises
`AnsibleError("included task files must contain a list of tasks", obj=data)`.
The default callback renders that as an `[ERROR]:` event on STDOUT with the
included file's own `Origin:` context (1:1 plus the first source line), then
the fatal result carries only `changed`+`msg`. The failure is booked by the
strategy, not as a normal task result: `ignore_errors: true` does NOT cover
it (this case pins failed=1 and the following task never runs).
krikri printed a bare `failed: [host]` + "Included tasks file must be a YAML
list: <path>" instead, and honored `ignore_errors:`.

