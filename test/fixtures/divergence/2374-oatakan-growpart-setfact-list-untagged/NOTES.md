# #2374 - oatakan.rhel_template_build prints an extra INJECT_FACTS_AS_VARS block

- Issue: https://github.com/weirdbricks/krikri/issues/2374
- Role: `oatakan.rhel_template_build` (round `logs___1796487818`, check phase, ubuntu)
- Class: check-mode output gap - one extra deprecation block

**What diverged.** `roles/oatakan.rhel_template_build/tasks/grow_part.yml`
sets `growpart_packages` from a container literal built around a fact:

    growpart_packages: "{{ ['cloud-utils-growpart'] + (['gdisk'] if ansible_distribution_major_version | int < 10 else []) }}"

Real ansible prints the deprecation once, at the set_fact value's own line
(`grow_part.yml:5:24` in the round, the only reading of a tagged fact), and
then stays silent when the next task reads `growpart_packages`. krikri printed
a second block Origin'd at that read (`grow_part.yml:9:11`, the `name:` of
`ensure growpart packages are installed`), so the check transcript carried 480
bytes of extra deprecation.

The tag rides ansible's injected fact VALUE, not the name, and the value the
write stored is a fresh list: the fact appears only inside a COMPARISON
(`| int < 10`) whose boolean is all the concatenation keeps, so nothing in the
stored list is tagged. krikri's container-literal shortcut treated any
container literal anywhere in the expression as proof the stored container
still held a tagged leaf, which is what made every later read of the name
warn.

**Fix.** `VarSubstitutor.container_literal_keeps_tagged_leaf?` now inspects
the literal OPERANDS of the expression and only counts one whose element is
itself the fact's own (identity-preserved) read - `[ansible_fqdn]` and
`['x'] + [ansible_distribution]` still warn, a fact read inside a comparison,
a filter or a grouping parenthesis does not. The reads of a literal's
elements are the only leaves the built container can hold, so this replaces
the coarser "a literal appears" test that came with #2117's fix.

**Fixture.** The failing task pair is copied verbatim from `grow_part.yml`
except that the second task asks `ansible.builtin.debug` with the same value
in `msg:` instead of `ansible.builtin.package` with it in `name:` (the install
needs a real host and its failure text differs between the engines); the read
of the set_fact name inside that param is the trigger, and real still
templates it. The role's remaining tasks mutate the machine and are left out.
`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6. The same decision is pinned directly by the
`container literal` cases in `test/integration/top_level_fact_deprecation_test.cr`.

**Host independence (#2953).** The transcript depends on the target's
`ansible_distribution_major_version`, so `library/pin_distro_facts.py`
reports it as `"9"`. It reaches the play as an injected fact, so the
deprecation behaviour under test is unchanged. `expected.out` was re-captured
with real ansible-core 2.21.6.
