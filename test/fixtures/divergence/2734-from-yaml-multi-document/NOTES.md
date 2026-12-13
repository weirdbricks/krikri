# #2734 - `from_yaml` silently returns the first document of a multi-document stream

- Issue: https://github.com/weirdbricks/krikri/issues/2734

**What diverged.** `from_yaml` is `yaml.safe_load`, which raises PyYAML's
ComposerError on a stream with a second document (`expected a single document
in the stream ... but found another document ...`). krikri called
`YAML.parse`, which silently keeps the first document. `from_yaml_all` is
`yaml.safe_load_all`, so it keeps every document, and an explicit empty
document (`---`) comes back as `None`.

**Fixture.** Single, leading-`---`, trailing-`...`, empty and empty-document
inputs pin the success shapes; the two-document stream pins the failure on
both the task-argument and `.j2` `template:` paths (the template content is
read back with `lookup('file', ...)` because a successful template task only
prints `changed`).
