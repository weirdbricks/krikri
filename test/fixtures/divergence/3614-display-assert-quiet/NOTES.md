# #3614 - assert quiet: handles every Ansible true spelling

- Issue: https://github.com/weirdbricks/krikri/issues/3614

The action plugin used a hand-rolled true? helper accepting only
true/yes/1/on, so quiet: y and quiet: t printed the verbose success dump
instead of the bare `ok: [host]` line.
