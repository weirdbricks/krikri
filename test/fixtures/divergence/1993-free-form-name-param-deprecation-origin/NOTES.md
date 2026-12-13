# #1993 - anarcher.docker: a free-form `name=` param's deprecation Origin is its `key=` token, not the task's `name:`

- Issue: https://github.com/weirdbricks/krikri/issues/1993
- Role: `anarcher.docker` (rocky, round round29931875)
- Class: output gap - the `Origin:` line of the INJECT_FACTS_AS_VARS
  deprecation block

**What diverged.** The role's first task calls apt in its free-form
key=value form and reads the deprecated top-level `ansible_kernel` fact in
the `name=` value:

```yaml
- name: Add linux-image-extra package (for AUFS)
  apt: name="linux-image-extra-{{ ansible_kernel }}"
    update_cache=yes
    cache_valid_time=86400
```

Real templated that param and Origin'd the deprecation at the `name=`
token on the directive's line (`tasks/main.yml:3:8`, excerpt lines 1-3).
Krikri's `param_key_line_index` scans for a `<key>:` line to place the
read, and the task's own `- name:` line above the directive qualifies as
one, so the fallback picked it and reported `2:9` - the task-name value
token, with the task-name line as the excerpt.

**Fix.** `ResultDisplay.param_key_line_index` now refuses that fallback
when a free-form module directive of the same task spells the param as
`<key>=`: with no key line holding the rendered text, the `<key>=` token
is the value real templated, so the caller falls through to
`free_form_param_origin` (which reports it). `free_form_param_origin`'s
scan was extracted into `free_form_key_token` so both share it.

**Fixture.** The failing task is kept verbatim except that the module is
`debug` instead of `ansible.builtin.apt` (which needs a root Debian host
and whose own failure text differs between the engines); the free-form
`name=` param under a task `name:` is the trigger, and real still
templates it and prints the deprecation. The role's other tasks all
mutate the machine and are left out. `expected.out` was captured with
`bin/krikri-capture-case` from real ansible-core 2.21.6.
