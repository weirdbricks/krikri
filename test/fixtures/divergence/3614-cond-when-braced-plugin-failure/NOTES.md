# #3614 - braced when: filter plugin failure crashes the whole run

- Issue: https://github.com/weirdbricks/krikri/issues/3614
- Task: `when: "{{ [1] | items2dict }}"` must fail the task with Ansible's
  `A 'when' expression failed: The filter plugin
  'ansible.builtin.items2dict' failed: ...` three-record chain, the fatal
  line and `...ignoring`, and continue to the next task.

**What diverged.** The braced-render rescue in evaluate_when did not catch
Krikri::FilterPluginError / FilterPluginTemplateError, so the plugin failure
escaped as an unhandled Crystal exception and killed the process.
