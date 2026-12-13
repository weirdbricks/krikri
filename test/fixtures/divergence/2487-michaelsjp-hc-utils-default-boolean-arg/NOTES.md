# 2487 - michaelsjp.ansible_role_bootstrap: default()'s boolean argument is not type-checked

- Issue: https://github.com/weirdbricks/krikri/issues/2487
- Role: `michaelsjp.ansible_role_bootstrap` (0.1.8, ubuntu), round round29947147,
  krikri 0.9.3582 (debug).
- Phase: check (block 25, "Download hc-utils").

## What diverged

`tasks/bootstrap_hc_utils.yml` builds the hc-utils URL from the role default
`bootstrap_hc_utils_version`:

```yaml
url: "https://packages.hetzner.com/hcloud/deb/hc-utils_{{ bootstrap_hc_utils_version|default('', '0.0.3-1_all') }}.deb"
```

The author meant `default('0.0.3-1_all')`, so the second positional argument -
jinja2's `boolean` flag - receives the STRING `0.0.3-1_all`. ansible-core 2.21's
`ansible_default` validates that argument's Python type before anything else
(`validate_arg_type('boolean', boolean, bool)`), so real fails the task while
finalizing the args:

    Task failed: Finalization of task args for 'ansible.builtin.get_url' failed:
    Error while resolving value for 'url': The filter plugin
    'ansible.builtin.default' failed: The 'boolean' argument must be of type
    'bool', not 'str'.

krikri's `default` accepted the second argument as long as it was not literally
`true`, so the template rendered (the flag was read as false), the URL came out
well-formed, and in check mode the task reported `changed` where real failed -
which is also why the check-phase block count and exit code diverged
(ansible=2/failed, krikri=0/ok).

Because ansible's `AnsibleTypeError` carries the offending value as its `obj`,
real's chain ends with one extra Origin-less record holding that value
(`Origin: <unknown>` plus `0.0.3-1_all`); krikri's chain stops at the plugin
wrapper. The fix reproduces both, for `{{ }}`/`.j2` rendering (the krikri-jinja
`default`/`d` registration) and for the hand-rolled filter engine behind `when:`
clauses and structured fallbacks, and it names the plugin by the spelling the
caller wrote (`| d(...)` reports `ansible.builtin.d`, live-verified).

## Case

`roles/` is the role's own `tasks/bootstrap_hc_utils.yml` and
`defaults/main.yml`, verbatim; the role's `tasks/main.yml` is trimmed to the
`Bootstrap Hetzner utils` import (the assert/base/ipv6/pip/hcloud steps only
set up a real host and never reach this task) and drops `become: yes` so the
case can replay locally. `ansible_distribution` (read by the task's `when:`)
comes from the round host's facts, so the playbook supplies it as a play var
and runs with `gather_facts: false`. The case runs in check mode, like the
round: the `.deb` is absent, so the failing task's `when:` is satisfied and
arg finalization is what real stops on.
