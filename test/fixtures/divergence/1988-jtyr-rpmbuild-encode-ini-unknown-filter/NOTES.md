# #1988 - jtyr.ansible_rpmbuild: unknown filter's Origin loses line + excerpt

- Issue: https://github.com/weirdbricks/krikri/issues/1988
- Role: `jtyr.ansible_rpmbuild` (round `logs___1795896306`, rocky, cold + warm + check)
- Class: output gap (template compile error's Origin block)

**What diverged.** The role's `rpmmacros.j2` calls `encode_ini`, a filter
ansible-core does not ship, so the template action fails while COMPILING the
file. Real tags that crash with the template file as Origin, then replaces the
tag's line with the Jinja syntax error's line and clears its column
(`_jinja_bits.create_template_error`), so the `[ERROR]` block prints
`Origin: <file>:3` followed by the 2-line excerpt and a full-line caret run.
krikri kept the bodyless `Origin: <file>` every other template crash uses -
732 vs 589 bytes for the block.

**Fixture.** The role's failing task verbatim (`tasks/main.yaml`, tags
included), with the play supplying the role defaults that its `src:`/`dest:`
read. The template is the role's `templates/rpmmacros.j2` byte for byte. The
render never completes, so nothing is written and no package is installed:
the compile error fires before either.

`expected.out` was captured with `bin/krikri-capture-case` from ansible-core
2.21.6 (the corpus's pinned parity target).
