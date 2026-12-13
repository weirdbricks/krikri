# #2457 - softasap.sa-vpn-softether: "SoftEther | configure lang.config" reports changed where real reports ok

- Issue: https://github.com/weirdbricks/krikri/issues/2457
- Role: `softasap.sa-vpn-softether` (round round29944965, ubuntu, cold+warm)
- Class: behavioural bug: the role's one `lineinfile` task came back
  `changed: [testhost]` where real ansible printed `ok: [testhost]`, which
  also moved the PLAY RECAP's `changed` count from 14 to 15.

**What diverged.** The task is

```yaml
- name: SoftEther | configure lang.config
  lineinfile:
    dest: "{{ softether_home }}/lang.config"
    regexp: "^(en|ja|cn)$"
    line: "{{ softether_lang }}"
    create: yes
  become: yes
```

and the file it edits is not the role's own: the role's preceding
`SoftEther | make` runs the bundled `vpnserver`/`vpncmd`, which write
`lang.config` as UTF-8-BOM + CRLF. Real ansible-core 2.20+ opens the
destination in text mode (`open(dest, 'r', encoding=...)`, the `encoding:`
option added in 2.20), and that open's default `newline=None` translates
every CRLF into `\n` before any line reaches the module. So real sees
`en\n`, its `^(en|ja|cn)$` matches, and the task is `ok` with the file
left byte-identical - on the cold and the warm run alike (both verified
on this box against 2.21.6).

krikri read the file as bytes and kept the `\r`s, so the line was
`en\r\n`: `$` had nothing to anchor to before the `\r`, the exact-line
fallback matched, and the byte comparison replaced it - `changed`, plus
an extra `en` line written into the file.

**Fix.** `plugins/lineinfile.cr` normalizes the decoded destination text
through the new `PluginHelpers::LineEditor.normalize_newlines` (CRLF and
a lone CR to `\n`, CPython's universal-newlines read) before splitting it
into lines. That also restores the other half of real's behaviour: a task
that really does change the language rewrites the WHOLE file from that
normalized view, so the CRLF endings go away (real 2.21.6 turns
`...Setting\r\nen\r\n\r\n` into `...Setting\nja\n\n`).

**Fixture.** The role's task verbatim, with `softether_home` pointed at
the case's scratch tree (nothing here needs root, so the `become:` is
dropped), preceded by the role's directory step and by a `copy` that
reproduces vpnserver's own `lang.config` byte for byte (BOM, CRLF comment
lines, `en` last). The `ok` for the configure task is the assertion.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.
