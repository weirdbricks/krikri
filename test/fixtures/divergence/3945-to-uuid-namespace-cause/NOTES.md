# #3945: to_uuid namespace failure keeps its detail inline instead of a caused-by stanza

Issue: https://github.com/weirdbricks/krikri/issues/3945

`to_uuid`'s namespace parse error fell through the generic JSON-filter rescue
with the detail merged onto the plugin wrapper and no cause record.
ansible-core raises `AnsibleFilterError` from inside its
`except (AttributeError, ValueError)` block, so Display prints the wrapper
period-terminated followed by a separate `<<< caused by >>>` record carrying
`Invalid value 'abc' for 'namespace': badly formed hexadecimal UUID string`.
The registration now raises the chained plugin failure and
`PluginFailure.chained_cause?` recognizes the namespace prefix, while
`uuid.UUID(None)`'s uncaught TypeError stays inline.

`expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`.
