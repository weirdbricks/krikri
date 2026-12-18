# 3044 - whole-span Jinja trim markers were evaluated as operators

- Issue: https://github.com/weirdbricks/krikri/issues/3044
- Role: `andrewrothstein.stunnel` (rocky), via its `andrewrothstein.gcc_toolbox`
  dependency's "Install gcc/make related OS packages..." task

**What diverged.** The task's `ansible.builtin.package.name` is a `|-` block
scalar whose whole value is one expression wrapped in Jinja whitespace-control
markers:

```yaml
name: |-
  {{- gcc_toolbox_cc_os_pkgs
      + gcc_toolbox_addl_os_pkgs
      + gcc_toolbox_make_os_pkgs -}}
```

Ansible evaluates `gcc_toolbox_cc_os_pkgs + gcc_toolbox_addl_os_pkgs +
gcc_toolbox_make_os_pkgs` and reports `changed`. Krikri's whole-span fast paths
sliced `{{`/`}}` off the raw text without removing the adjacent `-` markers, so
the leading marker became unary minus and the trailing one a dangling binary
operator, failing arg finalization with `Syntax error in template: unexpected
'end of print statement'`.

**Fixture.** The failing task's expression copied verbatim from the role's
`tasks/main.yml` with the role defaults, `package:` swapped for `debug:` (the
divergence happens during argument templating, before any module runs, and a
real package install would mutate the host). `expected.out` was captured from
real ansible-core 2.21.6 with `bin/krikri-capture-case`.
