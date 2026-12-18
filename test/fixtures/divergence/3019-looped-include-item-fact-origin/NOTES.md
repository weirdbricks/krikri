# #3019 - looped include_tasks: drops the item's fact tag inside the included file

- Issue: https://github.com/weirdbricks/krikri/issues/3019
- Class: output gap (missing INJECT_FACTS_AS_VARS blocks for reads of a
  looped include's item inside the included task)

## What diverged

The loop source renders `user: "{{ ansible_user_id }}"`, so the item's `user`
leaf is a deprecated top-level fact's own value. The looped `include_tasks:`
copies the rendered item into the loaded task as plain data, and krikri did
not carry the fact tag with it: `owner: "{{ u.user }}"` and
`group: "{{ u.user }}"` in `inner.yml` printed no deprecation block, while
ansible-core 2.21.6 prints one per templating operation, Origin'd at each
value token (group before owner, the order task post-validation renders them).

The directory path is under `playbook_dir` rather than the issue's fixed
`/tmp` path so the replay always starts from a fresh directory and sees the
same `changed` result.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.
