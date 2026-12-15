# #2870 - comment fails on a non-string operand

- Issue: https://github.com/weirdbricks/krikri/issues/2870

Real's `comment` calls `text.replace(...)`, so a list operand fails with
`The filter plugin 'ansible.builtin.comment' failed:
'_AnsibleLazyTemplateList' object has no attribute 'replace'`. krikri
stringified the value and leaked `JSON::Any(...)` internals into the output.
The fix only accepts a string operand and raises the operand's own class
otherwise.

`expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`; krikri output is never used as the recording.
