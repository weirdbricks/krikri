# #2344 - ezamriy.epel: a block's deprecation blocks printed ahead of the
# banner that raises the first of them

- Issue: https://github.com/weirdbricks/krikri/issues/2344
- Role: ezamriy.epel (v0.1.1)
- Class: output gap: the same five deprecation blocks in the same order as
  real, except the block clause's "Conditionals should not be surrounded by
  templating delimiters" one jumped ahead of everything

**What diverged.** The role's `tasks/main.yml:8-21` block is gated on
`when: "{{ epel_installed.rc != 0 and ansible_distribution_major_version
== '5' }}"`, which is false on the round's Ubuntu host, so the block was
skipped whole. Real evaluates a block's `when:` on the block's CHILDREN,
so for the first child the order is: the child's banner (templating
`{{ epel_release_file }}` reads a top-level fact, so
`INJECT_FACTS_AS_VARS` at `vars/main.yml:3:20`), then the clause's own
`INJECT_FACTS_AS_VARS` at `tasks/main.yml:21:9`, then its delimiters
block at the same Origin, then `skipping:`. krikri pre-evaluates the
block's condition and emitted the delimiters block there, ahead of all
three.

**Why krikri had it wrong.** The pre-evaluation is the only place that can
probe whether the clause's render is a string (which is what decides the
warning), but it is not a place real ever prints from: no `TASK [...]`
banner or name templating for the block happens there.

**Fix.** A block's pre-evaluation now only RECORDS the delimiters block,
per clause, on the block task; the skip path replays it after the first
child's banner, right behind that clause's fact block - the order issue
#1800 established for a single task's two blocks. A block whose condition
passes is covered by the children's own evaluation of the inherited
clause, which now names the BLOCK's `when:` token as the Origin and holds
its delimiters block until after the render, so both call sites print
where real does.

**Fixture.** The role's status probe and the block are copied verbatim
into a trimmed `roles/ezamriy.epel/`; the condition is false here, so the
block's `get_url:`/`yum:`/`file:` children never run and nothing on the
host is touched. `expected.out` was captured with `bin/krikri-capture-case`
from real ansible-core 2.21.6.

**Host independence (#2953).** The transcript depends on the target's
`ansible_distribution_major_version`, so `library/pin_distro_facts.py`
reports it as `"7"`. It reaches the play as an injected fact, so the
deprecation behaviour under test is unchanged. `expected.out` was re-captured
with real ansible-core 2.21.6.
