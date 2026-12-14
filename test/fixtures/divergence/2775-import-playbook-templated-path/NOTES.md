# #2775 - import_playbook templates its path with the entry's vars

- Issue: https://github.com/weirdbricks/krikri/issues/2775

**What diverged.** real's PlaybookInclude post-validates the
`import_playbook:` value through the Templar with the entry's own `vars:`
and `variable_manager.get_vars()` (the -e extra vars and the magic
`playbook_dir`) BEFORE it resolves the file, so `"{{ which }}.yml"` with
`vars: {which: child}` imports `child.yml`. krikri opened the literal text
`{{ which }}.yml`, reported "Unable to retrieve file contents", and
exited 1.

**Fixture.** One entry whose path is a template supplied by its own
`vars:`. `expected.out` is real ansible-core 2.21.6.
