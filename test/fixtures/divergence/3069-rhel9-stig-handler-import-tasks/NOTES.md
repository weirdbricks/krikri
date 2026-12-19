# 3069 - ansible-lockdown.rhel9_stig: handler import_tasks must find the role's tasks/ root

- Issue: https://github.com/weirdbricks/krikri/issues/3069
- Role: `ansible-lockdown.rhel9_stig` (ubuntu host, round `logs___1797651705`)
- Class: output differs; exit code differs (ansible 2, krikri 1)

**What diverged.**

`handlers/main.yml` has `ansible.builtin.import_tasks: file: warning_facts.yml`,
which targets the role's `tasks/warning_facts.yml`. Ansible's
`DataLoader.path_dwim_relative` searches the role's `tasks/` root as a
fallback even for a handler include, so the import resolves. krikri only
searched the handlers tree root and the role root, missed `tasks/`, fell
through to the playbook directory and aborted the whole run before the
role's first task (`Check OS version and family`) could fail its assert.

**Fixture.** The role's first task, the handler's `import_tasks` and
`tasks/warning_facts.yml` are kept verbatim; unrelated tasks/handlers are
trimmed. `ansible_facts` is pinned in the play so the assert's fail_msg is
independent of the capture machine's OS.

**Fix.** `PlaybookParser.resolve_include_path` keeps the raw handler/tasks
tree-root candidate and adds the role's `tasks/` directory as a normalised
fallback before the role root.
