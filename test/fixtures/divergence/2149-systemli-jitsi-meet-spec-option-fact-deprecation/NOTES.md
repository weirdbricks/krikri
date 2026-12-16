# 2149 - systemli.jitsi_meet: the argument-spec validation read of a spec option's fact

- Issue: https://github.com/weirdbricks/krikri/issues/2149
- Role: `systemli.jitsi_meet` (ubuntu), round `round29935338`
- Evidence: `logs___1796114695/systemli_jitsi_meet/compare_cold.diff`

## What diverged

The round's PLAY RECAP area differs: real ansible prints a second
`INJECT_FACTS_AS_VARS` block that krikri does not, Origin'd at the role's
`defaults/main.yml:148:26`:

```yaml
jitsi_meet_nat_local_ip: "{{ ansible_default_ipv4.address | default(ansible_all_ipv4_addresses[0]) }}"
```

## Why

`jitsi_meet_nat_local_ip` is declared in the role's
`meta/argument_specs.yml`, so ansible's auto-inserted "Validating arguments
against arg spec" task validates it. The `validate_argument_spec` action
collects every spec option present in `task_vars` and hands the whole dict to
one `templar.template(args)` call
(`ActionModule.get_args_from_task_vars`). Templating that value reads the
tagged top-level fact `ansible_default_ipv4`, so the deprecation prints at the
VALUE's own declaration - even though no task ever used the variable (the
round's play died at the debconf task two steps later).

Two properties of that call matter and both are pinned by the case: the block
is attributed to the value's declaration, and the single dict templating keeps
only its FIRST fact access (a second spec option reading a fact prints
nothing). krikri's validation loop templated each option's stored text
directly, with no value registered as being re-rendered, so the read had no
placeable Origin and stayed silent.

## Case

`playbook.yml` runs the role with its own `defaults/main.yml` and
`meta/argument_specs.yml` (both verbatim from the round's checkout), so the
block's Origin line is the round's own 148:26. The role's tasks are the
package/service work the round covers on a real host; they are replaced by one
`debug` task, since the divergence is entirely in the validation task.
`expected.out` is `bin/krikri-capture-case`'s capture from ansible-core
2.21.6.

`fakebin/ip` (reached through `env.txt`'s PATH) supplies the host's IPv4 default
route and address list, so the case does not depend on the replay machine's
network (issue #2952).
