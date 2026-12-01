# 2152 - wcm_io_devops.aem_dispatcher: `apachectl -v`'s skipped result indexed past the end

- Issue: https://github.com/weirdbricks/krikri/issues/2152
- Role: `wcm_io_devops.aem_dispatcher` (ubuntu), round `round29935326`
- Evidence: `logs___1796114695/wcm_io_devops_aem_dispatcher/compare_check.diff`

## What diverged

Under `--check` the role's `tarball_name.yml` fails the `Create
apache_version variable.` task on real ansible and passed on krikri:

```
- [ERROR]: Task failed: Finalization of task args for 'ansible.builtin.set_fact' failed: Error while
-   resolving value for 'apache_version': object of type 'list' has no attribute 2
+ ok: [testhost]
```

Krikri then built a tarball name out of the "undefined" sentinel
(`dispatcher-4.3.3-apacheundefined-linux-x86_64-ssl1.1.tar.gz`) and failed
later, at an unrelated `copy` task - 39 check-mode blocks against ansible's 32.

## Why

```yaml
apache_version: "{{ _apache_version.stdout.split()[2].split('/')[1] }}"
```

`Get installed version of Apache.` is a `shell` task, so a check-mode run
skips it: the registered `_apache_version.stdout` is `""`, `"".split()` is an
empty list, and `[2]` runs off its end. Real ansible raises that as soon as the
subscript fails (the same "object of type 'list' has no attribute N" wording a
trailing index gets).

Krikri's own strictness probe for bracket indexes
(`Krikri.bracket_index_failure_message`) only walked indices that are the
expression's LAST step, so an index followed by more chain steps
(`.split('/')[1]` here) was invisible to it: the value degraded to the lenient
`undefined` sentinel and the task ran green.

## Case

`playbook.yml` runs the role's `tasks/tarball_name.yml` verbatim (copied from
the round's checkout) under `--check`, with `main.yml` trimmed to the include
that reaches it - the rest of the role is unreachable once the task fails, and
is real-host package/service work. `expected.out` is `bin/krikri-capture-case`'s
capture from ansible-core 2.21.6.
