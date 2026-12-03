# manala.deploy: setup > Create structure

- issue: https://github.com/weirdbricks/krikri/issues/2286
- role: manala.deploy
- round dir: `logs___1796311735/manala_deploy` (round round29938549, rocky, krikri 0.9.3430 at commit acd3523396c7)
- phase: cold and warm, "block 4 TASK [manala.deploy : setup > Create structure]"

## What diverged

The role's own defaults leave the deploy root blank:

```yaml
# Dirs
manala_deploy_dir:          ~
```

so `tasks/setup.yml`'s `path: "{{ manala_deploy_dir }}"` renders to Python
None. Real ansible's required-argument check is a key *presence* check
(`required and k not in parameters` in `check_required_arguments`), and the
`path`-typed coercion then turns that None into the empty string
(`check_type_str`'s documented `None -> ''` equivalency), so the module runs
with `path = ''` and crashes at its first `os.makedirs('')`:

```
[ERROR]: Task failed: Module failed: [Errno 2] No such file or directory: ''
fatal: [testhost]: FAILED! => {"changed": false, "msg": "Task failed: Module failed: [Errno 2] No such file or directory: ''"}
```

krikri's `deploy_helper` port tested the path param with `String#presence`,
so a null or empty path looked ABSENT and the task failed a step earlier with
a bare `missing required arguments: path` (no "Task failed: Module failed:"
chain, different recap counters). `plugins/deploy_helper.cr` now gates the
required check on key presence, matching real, and reports a rejected
`os.makedirs` with Python's OSError wording inside the module-crash chain.

## The case

The play hands over the whole role, as the round did, and `roles/` carries
that role's `tasks/` and `defaults/` verbatim - the blank `manala_deploy_dir`
default is part of the trigger, so it is the role's own file, not a
substitute. Only `become: true` and `gather_facts: true` are dropped from the
round's play: the corpus never escalates and the divergent value is resolved
before either matters (which is why the round's recap counted the gathered
fact as `ok=1` and this one starts at `ok=0`).

The transcript is the task's own failure: the `[ERROR]` block naming the
ENOENT text, `Origin:` pointing into the role's setup.yml, and the fatal
result carrying that same text in `msg`. Captured from real ansible-core
2.21.6 with `bin/krikri-capture-case`; after the fix krikri's transcript is
byte-identical.
