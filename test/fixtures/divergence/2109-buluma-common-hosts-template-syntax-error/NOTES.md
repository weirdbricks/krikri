# #2109 - buluma.common: template file that does not compile

- Issue: https://github.com/weirdbricks/krikri/issues/2109
- Role: `buluma.common` (round `logs___1796067942`, rocky, cold + warm + check)
- Class: output gap (a template file's compile error takes the wrong wording
  and loses its cause Origin)

**What diverged.** The role's `templates/hosts.j2` quotes `ansible_facts`
inside a subscript, so the file never compiles:
`hostvars[host]['ansible_facts['default_ipv4']']`. Real hands the source to
its Jinja environment, which raises an uncaught TemplateSyntaxError -
`Task failed: Syntax error in template: expected token ',', got
'default_ipv4'` - and tags the `[ERROR]` block's cause with the template file
at the failing line, excerpt and full-line caret included. krikri kept the
generic `Failed to render template: line 6: expected "]", got
"default_ipv4"` wording and printed no cause block at all - 878 vs 511 bytes
for the block.

**Fixture.** The role's failing task verbatim, `when:`/`block:`/`rescue:`
included, with the template byte for byte from the role's
`templates/hosts.j2`. Only `dest:` moves off `/etc/hosts` (to a path under
`/nonexistent-krikri-2109`): the file never renders, so nothing is written in
either engine, and the case cannot touch a real host even if that changes.

`expected.out` was captured with `bin/krikri-capture-case` from ansible-core
2.21.6 (the corpus's pinned parity target).
