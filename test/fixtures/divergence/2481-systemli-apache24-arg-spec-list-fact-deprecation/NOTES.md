# 2481 - systemli.apache24: a spec option's LIST value reads a top-level fact

- Issue: https://github.com/weirdbricks/krikri/issues/2481
- Role: `systemli.apache24` (rocky), round `round29946934`
- Evidence: `logs___1796813988/systemli_apache24/compare_cold.diff` (cold and
  warm differ the same way)
- Class: output gap (line-warning): the
  `INJECT_FACTS_AS_VARS` block and the `apt` module's
  `Updating cache and auto-installing missing dependency: python3-apt`
  warning print in the opposite order.

## What diverged

Real ansible prints the deprecation block BEFORE the apt task's module
warning; krikri printed it after:

```diff
 PLAY RECAP *********************************************************************
 testhost                   : ok=2    changed=0    unreachable=0    failed=1    skipped=0    rescued=0    ignored=0   

+[WARNING]: Updating cache and auto-installing missing dependency: python3-apt
 [WARNING]: Deprecation warnings can be disabled by setting `deprecation_warnings=False` in ansible.cfg.
 [DEPRECATION WARNING]: INJECT_FACTS_AS_VARS default to `True` is deprecated, ...
 Origin: <WORK>/roles/systemli.apache24/defaults/main.yml:6:5
 ...
-[WARNING]: Updating cache and auto-installing missing dependency: python3-apt
```

## Why

The block comes from the role's `defaults/main.yml`:

```yaml
apache24_packages:
  - apache2
  - apache2-utils
  - "{{ 'python3' if ansible_python.version.major | int == 3 else 'python' }}-passlib"
```

`apache24_packages` is declared in the role's `meta/argument_specs.yml`, so
the auto-inserted "Validating arguments against arg spec" task collects it
out of task_vars. `validate_argument_spec`'s action hands every collected
option to ONE `templar.template(args)` call, which recurses into containers,
so reading that leaf happens at the VALIDATION task - before the failing
`apt` task runs - and the callback displays the block under it. krikri
registers only a STRING option value as the value being re-rendered
(`VarSubstitutor.with_value_declaration_origin`), so a list/dict option's
read had no placeable Origin: it stayed silent at the validation task and
only printed two tasks later, when the apt task's own args consumed the
variable - after that task's module warning.

## Case

`playbook.yml` runs the role with its own `defaults/main.yml` and
`meta/argument_specs.yml` (both verbatim from the round's checkout), so the
block's Origin line is the round's own `6:5`. The role's tasks are the
package/config work the round covers on a real host; they are replaced by one
`debug` task, since the divergence is entirely in the validation task.
`expected.out` is `bin/krikri-capture-case`'s capture from ansible-core
2.21.6.
