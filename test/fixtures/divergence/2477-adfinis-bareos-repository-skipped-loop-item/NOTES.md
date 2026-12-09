# #2477 - adfinis.bareos_repository prints a block per dict leaf on a skipped loop

- Issue: https://github.com/weirdbricks/krikri/issues/2477
- Role: `adfinis.bareos_repository` (round round29946916, cold and warm, rocky)
- Class: output gap - thirteen extra INJECT_FACTS_AS_VARS blocks

**What diverged.** The role's `vars/main.yml` builds `bareos_repository_url`,
`bareos_repository_gpg_key` and `bareos_repository_gpg_key_path` out of dicts
whose leaves each read `ansible_distribution` / `ansible_distribution_major_version`
/ `ansible_os_family`, and `bareos_repository_list` embeds those values. Every
looped task over that list is skipped on a non-RHEL host, and a skipped looped
task still renders its items: real labels each item of the skip display, so
templating walks the leaves.

Real does that walk inside the loop keyword's own templating operation, whose
shared deprecate tag keeps only the FIRST fact access - one block, at
`bareos_repository_url`'s declaration (`vars/main.yml:32:24`). krikri rendered
the display items with no operation identity, so every leaf's cached read
replayed at its own declaration: the run printed twelve more blocks
(`vars/main.yml:13:14` through `:48:33`) that a real run does not have, growing
both phases' PLAY RECAP block from 2730 to 11549 bytes.

**Fix.** `TaskExecutor#print_skipped_looped_task` now renders the display items
inside `with_loop_source_site(task)`, the same operation identity the executed
path's render (`executor_loops`' `execute_looped_task`) already used, so the
leaves of one loop's item render collapse to the single block real prints.

**Verified** byte-for-byte against ansible-core 2.21.6 on the role's
`tasks/main.yml` (cold and warm shapes) and on the reduced case below, which
keeps the role's `vars/main.yml`, `defaults/main.yml` and argument spec verbatim
and its two looped tasks' shape; only the `when:` clauses name a package manager
no host has (so nothing writes a package manager's config) and the apt block's
handler/template destination moved into the scratch tree. Pinned by the spec
`INJECT_FACTS_AS_VARS deprecation from a skipped loop's item render` in
`test/integration/inject_facts_deprecation_test.cr`.
