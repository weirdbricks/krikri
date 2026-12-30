# file: attributes diff drops Ansible's '=' operator prefix for bare values

- issue: #3747
- task: file: {path: ..., attributes: i} with check_mode and diff
- divergence: Ansible's basic.py `set_attributes_if_different` defaults
  `attr_mod` to `'='` and writes `diff['after']['attributes'] =
  '%s%s' % (attr_mod, attributes)`, so a bare value records `"=i"`. krikri
  recorded bare `"i"`.

## Corpus fit

The issue's repro runs as a localhost playbook. Only the path is adapted to
`{{ playbook_dir }}/attr` so the replay stays inside its scratch tree.
`inventory.ini` pins the interpreter on the `[local]` host, the spelling both
engines read alike. A stubbed `lsattr` on the task's `PATH` reports no flags:
the real tool exposes the host filesystem's extents flag (`e` on ext4, none on
tmpfs), and the capture and replay scratch trees live on different
filesystems, so the diff's `before` value would otherwise depend on the host.
`env.txt` sets `PYTHONWARNINGS=ignore` to silence Python's import-time
deprecation noise on stderr.

Capture it with:

    bin/krikri-capture-case test/fixtures/divergence/3747-file-attributes-diff-equals
