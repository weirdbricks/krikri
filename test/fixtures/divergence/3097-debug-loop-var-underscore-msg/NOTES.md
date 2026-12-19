# Issue #3097

Role `HomeSecExplorer.sshaudit` (task "Results ssh-audit before and after
hardening") loops a `debug: msg:` task with
`loop_control: loop_var: "__hsesa_sshaudit_out"`.

krikri's debug msg-result cleaner kept every `_`-prefixed key, so the custom
loop variable leaked into the dump as `"__hsesa_sshaudit_out": ...`. Ansible
2.21.6 keeps only `_DEBUG_ALLOWED_KEYS` plus `_ansible_*` private keys (the
latter already stripped before the dump), so the loop binding is removed.
