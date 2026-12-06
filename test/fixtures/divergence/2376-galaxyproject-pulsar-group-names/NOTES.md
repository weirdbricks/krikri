# #2376 - galaxyproject.pulsar loses three INJECT_FACTS_AS_VARS blocks

- Issue: https://github.com/weirdbricks/krikri/issues/2376
- Role: `galaxyproject.pulsar` (round round29941657, cold and warm, rocky)
- Class: output gap - three deprecation blocks krikri never printed

**What diverged.** `roles/galaxyproject.pulsar/tasks/paths.yml` loops
`Get group IDs for pulsar users` over `"{{ __pulsar_user_name }}"`, which
resolves to `pulsar_user: "{{ ansible_user_id }}"` - a deprecated fact's own
VALUE. ansible tags that value, echoes it back into every per-item result as
`item`, and a later read of it warns again. Three reads real warns about and
krikri did not:

1. the block's own
   `remote_user: "{{ pulsar_remote_users.root | default(__pulsar_remote_user) }}"`,
   whose `default()` argument is a `set_fact` copy of that value (Origin: the
   keyword's value token);
2. `with_items: "{{ __pulsar_passwd_result.results }}"`, rendered inside the
   lookup invocation, which carries no source position - real prints its
   `While processing 'invoke_lookup()'` headline over `Origin: <unknown>`;
3. `loop_control.label: "{{ item.item }}"`, which reaches the echoed tagged
   member (Origin: the label's value token).

The failing item's echoed `deprecations` list was short for the same reason:
krikri never filed the bare loop-var read (`While processing 'item'`) on the
per-item result.

**Fix.** One mechanism, one emitter each:

- `VarSubstitutor.emit_registered_result_read_deprecation` now decides which
  SHAPE a registered-aggregate read prints in (the keyword's Origin for
  `loop:`/`with_list:`, the unplaced lookup frame for any other `with_*:`),
  and `VarSubstitutor.registered_result_item_tagged_paths` exposes the same
  registry per item.
- `TaskExecutor#render_task_remote_user` renders the `remote_user:` keyword
  as its own templating operation, ahead of the become family, and the parser
  inherits a block-level `remote_user:` the way it already inherited
  `become_user:` (it was ignored outright, so those children also connected
  as the play's user).
- `TaskExecutor#loop_item_tagged_paths` / `#label_reads_tagged_path`
  answer whether an item carries a tag and whether the label's own template
  reaches it; the item's label block is now raised inside its
  DeferredWarningContext, so it lands on the registered result too.
- `ResultDisplay.emit_unplaced_top_level_fact_deprecation` files the
  `While processing '<template>':` prefix in the result entry's `msg`, which
  is where ansible puts it.

**Verified** byte-for-byte against ansible-core 2.21.6 on a local run of the
role (stdout and stderr both), and pinned by this case plus three specs in
`test/integration/inject_facts_deprecation_test.cr`.

**Ordering.** The blocks also have to reach the console BEFORE the failing
item's `[ERROR]` chain: real's callback renders a result's captured
deprecations first, then the exception detail the result carries. That
ordering is across the two streams (blocks on stderr, chain on stdout), so
this case's `expected.out` - stdout followed by stderr - cannot see it; the
two `[ERROR] chain` specs in the same file pin it against one merged stream
instead, and both failed before the chain emitter replayed the held blocks.

**Two more places the round's bytes pinned**, neither visible in this case:

- The round's inventory named the connection user (`ansible_user=root`),
  which makes real's PlayContext overwrite `remote_user:` with that
  variable's value, so the keyword's own template is only rendered by the
  task's post-validate - its block lands AFTER `become_user:`'s (paths.yml
  `:65` then `:63`) instead of before it, as it does under `-i localhost,`.
  Pinned by both `remote_user:` specs.
- The role ran over SSH, i.e. through the batched loop path, which filed no
  label read on the item's own result: the failed items' echoed
  `deprecations` lists were one entry shorter than real's. Pinned by the
  batched-loop label spec.
