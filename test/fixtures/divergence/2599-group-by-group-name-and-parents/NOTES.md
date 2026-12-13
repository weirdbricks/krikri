# #2599 - group_by: the group name, parents and the edges real refuses

- Issue: https://github.com/weirdbricks/krikri/issues/2599
- Source: found while reviewing krikri's `group_by` handling for #2599 (its
  one recorded kpg state finding, signature `state:084b72102d6d`, turned out
  to be #2254's already-fixed get_url backup name, so the review continued
  against real ansible-core 2.21.6 directly).

**What diverged.** Four behaviours of `ansible.builtin.group_by`:

1. The key's spaces were dashed before creating the group. Real hands the raw
   templated key to the inventory, whose `Group()` only warns about invalid
   characters under the default `TRANSFORM_INVALID_GROUP_CHARS=never` and
   keeps the name - so `key: web grp tier` creates a group literally named
   `web grp tier` (`group_names`/`groups` report it that way) while the
   registered result still says `add_group: web-grp-tier`. krikri created
   `web-grp-tier` and printed no warning.
2. No `[WARNING]: Invalid characters were found in group names but not
   replaced, use -vvvv to see details` was printed for a newly created group
   whose name has an invalid character (space, hyphen, comma, leading digit).
3. Adding a brand-new parent group (or the parent link itself) was not
   counted as a change, and a key naming a parent group the host already
   reached through one of its children was counted as one - real does the
   opposite: `changed:` for the new parent, `ok:` for the transitive
   membership.
4. The two edges real's `add_child_group` refuses were silently stored: a
   self-edge (`key: all` defaults `parents: [all]`) and an edge that closes a
   cycle. Real fails the task with `Task failed: can't add group to itself`
   / `Task failed: Adding group '<child>' as child to '<parent>' creates a
   recursive dependency loop.`

A `groups` magic-var staleness found with the same review (a same-play
`groups['<new group>']` read kept the pre-group_by snapshot unless some
`register:` happened to bump the vars generation) is covered by the same fix,
as is the changed-counter on a group that only gained a parent.

**Known residual (not covered here).** `parents: "p1,p2"` (a YAML string) is
ONE parent name containing a comma in real; krikri splits it. Both forms
arrive on the executor's comma-joined param wire as the same text, so
distinguishing them needs a parser-level list marker - tracked separately.

**Fixture.** One play over a `[local]` inventory whose `outer` group has
`local` as its child, exercising each shape above and reporting the
registered results, `groups` and `group_names`. The two failing tasks carry
`ignore_errors: true` so the transcript keeps going.
