# #3587 - retries: and connection: fail when they resolve to omit

- Issue: https://github.com/weirdbricks/krikri/issues/3587
- Task: retries:/delay:/connection: keywords whose template resolves to omit
- Class: tier 1 behaviour (a valid task failed on keyword conversion)

**What diverged.** `retries: "{{ omit }}"` (and `nope | default(omit)`)
failed int conversion instead of behaving like an omitted `retries:` (the
implicit 3 attempts apply only when `until:` is present; without `until:`
the task runs once). `delay: "{{ omit }}"` likewise failed its float
conversion instead of using the default 5s. `connection: "{{ omit }}"` became
the literal sentinel string and failed "connection plugin not found" instead
of using the inherited block/play keyword, an `ansible_connection` variable,
or the default plugin. Block-level `connection:` inheritance itself was also
missing, and the eager plugin pre-upload pass could pre-book a host
unreachable before a task's own connection keyword ran. `always-fail` stands
in for the dead ssh endpoint.
