# #2451 - apham0001.pure_ftpd loses every read that reaches a set_fact-stored tagged value

- Issue: https://github.com/weirdbricks/krikri/issues/2451
- Roles: `apham0001.pure_ftpd` (round round29944999, cold and warm, ubuntu),
  `PeterMosmans.apache2` (round round29944945; its skipped-item label shape is
  the earlier corpus case `2451-petermosmans-apache2-security-conf-label`)
- Class: output gap - four INJECT_FACTS_AS_VARS blocks krikri never printed

**What diverged.** `roles/apham0001.pure_ftpd/tasks/configure.yml` compiles its
config dict with `set_fact: pureftpd_config_compiled`, and one member of that
default dict - `MaxClientsPerIP` - is the template
`"{{ ansible_processor_cores }}"`. ansible stores the OBJECT the value template
produced, so the deprecated fact's own resolved value stays TAGGED and every
later templating operation that reaches it warns again:

- resolving the `with_dict: '{{ pureftpd_config_compiled }}'` source renders the
  container inside the lookup machinery, which carries no source position, so
  the block loses its Origin and prints `While processing 'invoke_lookup()':`
  over `Origin: <unknown>`;
- the `when: pureftpd_config_compiled[item] is not defined` clause subscripts
  the tagged member, Origin'd at the clause's own value token - and stays
  SILENT for an item that subscripts an untagged member;
- the `template: src: config.j2` task renders `item.value`, Origin'd at the
  template file;
- labelling each loop item resolves the loop variable as a bare, untagged
  template, printing `While processing 'item':` over `Origin: <unknown>`.

krikri printed the write's own block (Origin'd at the member's default) and
none of the four, so both phases' PLAY RECAP block shrank by 314 bytes.

**Fix.** ansible's tag rides the VALUE, and krikri modelled that tag only for a
loop item (the render probe) and a registered aggregate (one registry), so a
`set_fact:`-stored value lost it. `VarSubstitutor#set_fact_tagged_paths`
computes from the write's as-written text where such a value sits inside the
stored object (a bare fact copy tags the value itself, an empty path), and
`#record_set_fact_tagged_paths` files those paths in the one
`@@stored_tagged_value_paths` registry a `register:` write already feeds.
Every read site now asks the same question through
`VarSubstitutor#emit_stored_tagged_value_read_deprecation` (the live resolver),
`#tagged_read_at?` (a template file's own static walk) and
`#tagged_value_read_in_expression?` (an unbraced `when:` clause, which never
reaches the renderer), with `ExpressionReadPaths#reads_member_any?` covering the
access a test makes. The loop executor seeds each item's tagged paths from that
registry by the value's own identity, which is what puts the tag on the
`{'key': ..., 'value': 8}` items a `with_dict:` source produces.

A skipped loop item's own clause blocks now also keep the range that replays
them ahead of its `skipping:` line - real prints them from the item's
DeferredWarningContext, before that line.

**Verified** byte-for-byte against ansible-core 2.21.6 on this role's
`configure.yml` (cold and warm), on the same shapes with `loop:`/`with_items:`
sources, on a tagged SCALAR copy (`with_items: "{{ copied_fact }}"`, whose
keyword block, lookup invocation, msg read and label all warn) and on reads of
an untagged sibling, which stay silent. Pinned by two specs in
`test/integration/inject_facts_deprecation_test.cr`.
