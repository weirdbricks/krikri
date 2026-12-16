# #2372 - veselahouba.docker: a plain multi-line `when:` scalar's deprecation Origin is its first content line

- Issue: https://github.com/weirdbricks/krikri/issues/2372
- Role: `veselahouba.docker` (ubuntu, round round29941525)
- Class: output gap - the `Origin:` block of the INJECT_FACTS_AS_VARS
  deprecation (line, column and the excerpt's start line)

**What diverged.** The role's first task gates itself on a `when:` written
as one plain multi-line scalar - nothing after the colon, the expression on
the following lines:

```yaml
  when:
    (ansible_distribution == 'Debian' and ansible_distribution_major_version is version('9','>') or
    ansible_distribution == 'Ubuntu' and ansible_distribution_major_version is version('16','>'))
```

Real ansible reads that as ONE YAML node whose start mark is the first
content line's own first character, and Origin'd the deprecation at
`tasks/main.yml:6:5` (the `(`). Krikri reported the `when:` key line's
just-past-the-colon position (`5:8`), so both the `Origin:` line and the
excerpt it prints were wrong.

**Fix.** `ResultDisplay.conditional_value_origin` now records the first
deeper, item-less line of an otherwise empty conditional key and returns it
as the Origin, the same attribution `locate_conditional_origin` already
gives the `[ERROR]` chain. A fact named only on a later continuation line
still reports the scalar's first line, because real templates the whole
scalar as one operation (live-verified against 2.21.6).

**Fixture.** The role's own failing task is kept verbatim (a `set_fact`,
which mutates nothing), so the play runs the real role path; the role's
remaining tasks install docker from apt and are left out. `expected.out`
was captured with `bin/krikri-capture-case` from real ansible-core 2.21.6.

## Host independence (issue #2951)

`library/pin_distro_facts.py` pins the distro facts the case reads, as injected
module facts, so the transcript does not depend on the recording host.
