# #3616 - register: shares set_fact/register precedence tier

- Issue: https://github.com/weirdbricks/krikri/issues/3616
- Task: register: writes live in Ansible's nonpersistent/set_fact cache
  tier, above include_vars and task vars/play vars (and last write wins
  against set_fact), not below task vars/include_vars.

**What diverged.** @registered_vars was merged in base_context_a_for,
below role vars/task vars/include_vars. It now merges in base_context_b_for
after included/failure vars and before set_facts (so last-write-wins
bookkeeping is preserved), including the delegated vars path.
