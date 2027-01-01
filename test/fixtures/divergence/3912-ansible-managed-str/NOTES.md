# ansible_managed ignores DEFAULT_MANAGED_STR (issue #3912)

`TemplateMetadata.generate` hardcoded `"Ansible managed"` instead of reading
`[defaults] ansible_managed` from ansible.cfg, formatting `{host}`/`{uid}`/
`{file}` and strftime-ing at the template file's mtime the way ansible-core's
`_generate_ansible_managed` does. `ansible.cfg` sets
`ansible_managed = Built %Y from {file}`; the task fixes the source mtime to
2026 so the strftime result is stable, then renders and prints the result. Real
ansible writes `Built 2026 from managed.j2`.

- issue: #3912
- real: ansible-core 2.21.6, `Built 2026 from managed.j2`
