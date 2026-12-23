# #3248 - piatrou.user task-name warning blames the non-selected inline-conditional arm

- Issue: https://github.com/weirdbricks/krikri/issues/3248

**What diverged.** The first task's name joins `USER_PP_GROUP_LIST`, whose
`USER_PP_BASE` value is `{{ user_group.base if user_group is defined and
'base' in user_group else user_name }}` with neither variable defined. Real
ansible reports one template error, blaming the selected else arm
(`'user_name' is undefined`). Krikri's `output: true` name render disabled
the inline-conditional lazy-arm carve-out, blamed the non-selected access
arm (`'user_group' is undefined`) and then appended a spurious `template
potentially truncated` error.

**Fixture.** The role's failing first task and its `vars/main.yml` /
`defaults/main.yml` are copied verbatim, adapted to localhost; the task fails
at name templating before the group module runs. `expected.out` is real
ansible-core 2.21.6.
