# 3739 - template_action_plugin treats empty newline_sequence as absent

Issue: https://github.com/weirdbricks/krikri/issues/3739

Ansible's template action only defaults `newline_sequence` when the key is
missing (`args.get('newline_sequence', DEFAULT_NEWLINE_SEQUENCE)`). An
explicit `newline_sequence: ""` reaches the allowed-value check and fails the
task with `newline_sequence needs to be one of: \n, \r or`. krikri treated
an empty string as absent and defaulted it to "\n", so the task succeeded.
