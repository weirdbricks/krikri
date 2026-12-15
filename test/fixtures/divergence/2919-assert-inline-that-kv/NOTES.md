# #2919 - assert's inline `that=` shorthand

- Issue: https://github.com/weirdbricks/krikri/issues/2919
- Class: behaviour (tier 1: the process crashed on shorthand real accepts)
  plus structured output (the k=v Origin the failing chain and the
  delimiters deprecation carry)

**What diverged.** `assert` written as a free-form `key=value` task
(`ansible.builtin.assert: that="{{ 1 == 1 }}"`) is legal Ansible syntax, and
ansible's `parse_kv` leaves `that` a bare string which its assert action
wraps as one condition (`that = [that]`). krikri's playbook k=v branch copied
the value through verbatim while its hash branch (and its ad-hoc `-a` path)
encoded the JSON array the plugin decodes, so the plugin's
`Array(String).from_json` raised `JSON::ParseException` out of the action and
the whole run died with `Unhandled exception`, rc 1 - where real passes the
first task (rc 0) and fails the second with
`Task failed: Error while evaluating conditional: 'hi' is undefined` (rc 2).

**Why.** The k=v branch now wraps `that` as a single condition string on the
array wire exactly like the ad-hoc path, and `decode_that_items` treats a
non-array wire as one condition instead of raising. The free-form form's
Origin is its `that=` token (real reports column 31 on the task line), so
the source locator learned that shape too - without it the failing task lost
its `[ERROR]`/`Origin` chain and the passing one lost the delimiters
deprecation block real prints.
