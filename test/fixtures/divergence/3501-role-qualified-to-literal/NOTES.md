# #3501 - handler notify matching is exact (own-role label or bare name), templated names render play-level

- Issue: https://github.com/weirdbricks/krikri/issues/3501
- Class: output gap (notify-time and flush-time handler predicates disagreed)

**What diverged.** Ansible's `search_handlers_by_notification` (strategy/__init__.py) matches a notification exactly against {handler name, `get_name(include_role_fqcn=False)`, `get_name(include_role_fqcn=True)`}, after templating each handler name once with play-level vars (no host vars); `listen:` topics compare verbatim. Krikri also stripped any `"X : "` qualifier from the notification and matched the bare suffix (and rendered templated names per-host at flush), so wrong qualifiers spuriously matched, qualified listen topics spuriously matched at notify time only, and per-host templated names could match at flush but not at notify (or vice versa).

**Fixture.** See below; `expected.out` captured from pinned ansible-core 2.21.6 with bin/krikri-capture-case.

A qualified notify DOES match a play handler literally named `myrole : restart svc` in real ansible (its bare name is that whole string): handler runs rc=0. At flush, krikri stripped the notification qualifier, compared only `restart svc`, and silently never ran it.
