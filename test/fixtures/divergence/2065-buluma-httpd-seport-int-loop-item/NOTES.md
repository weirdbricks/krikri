# #2065 - buluma.httpd: a filter-chain loop item's native int type

- Issue: https://github.com/weirdbricks/krikri/issues/2065
- Role: `buluma.httpd` (round round29933561, rocky, cold+warm)
- Class: output gap (the registered `item` value's type)

**What diverged.** The role's "Allow connections to custom port" task loops
over `["{{ httpd_port }}", "{{ httpd_ssl_port | default(omit) }}"]`. Real
ansible types each whole-span loop entry natively, so both iterations were
ints; krikri stringified the second entry (a filter chain, which misses the
bare-reference fast path in `deep_render_item`) and showed `"443"` where real
showed `443`:

```
-failed: [testhost] (item=443) => {..., "item": 443, ...}
+failed: [testhost] (item=443) => {..., "item": "443", ...}
```

**Fixture.** The role's failing task verbatim, with the role's selinux block
wrapper dropped (the task fails before that state matters on this box) and
`httpd_port`/`httpd_ssl_port` set to the role defaults the round used. Real
ansible on this box fails the module's own `seobject` import gate, which is
exactly the round's failure shape and prints both items, so the int-vs-string
difference is what the transcript pins.

`inventory.ini` pins `/usr/bin/python3.13` rather than the usual
`/usr/bin/python3`: the library gate reports the interpreter that runs the
module, and krikri's `missing_python_library` names the interpreter
discovery's first hit (`python3.13`) where real names the pinned path, so
only an explicit `python3.13` pin makes the two transcripts agree. That
difference is a separate divergence, not part of this issue.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.
