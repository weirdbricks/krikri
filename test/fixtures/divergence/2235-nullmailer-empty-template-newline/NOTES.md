# 2235 - lifeofguenter.nullmailer's empty-rendering templates write a newline

Issue: https://github.com/weirdbricks/krikri/issues/2235 (round 29937150,
`lifeofguenter.nullmailer`, ubuntu, krikri 0.9.3391).

## What diverged

The role's `tasks/nullmailer.yml` "Configure nullmailer" is a
`template:` loop over eight config files. Two of them render to nothing:
`adminaddr.j2` is just `{{ nullmailer_adminaddr }}` (default `''`) and
`defaultdomain.j2` is `{{ nullmailer_defaultdomain }}` (`ansible_domain`
on a host with no domain). Real Ansible still writes the template
SOURCE's trailing newline into those files, so they end up 1 byte
(`"\n"`); krikri wrote a 0-byte file.

That difference is invisible on a cold run (both report `changed`), but
the role installs the `nullmailer` package after this task, and the
install leaves those files empty. On the round's warm phase real Ansible
then saw its expected `"\n"` against an empty file and reported
`changed` for `adminaddr` and `defaultdomain`, while krikri saw its
expected `""` and reported `ok`:

```
ansible: changed,changed,changed,ok,ok,ok,ok,ok
krikri:  changed,ok,ok,ok,ok,ok,ok,ok
```

## What this case replays

The role's task YAML with the role's own templates under `templates/`.
`become`, `owner` and `group` are dropped so the task runs against
localhost as the invoking user; `with_items` keeps the four items whose
content matters here. The first tasks prepare `etc/nullmailer` and leave
`adminaddr`/`defaultdomain` empty, standing in for the package install
that emptied them between the round's cold and warm runs.

## Expected outcome

Real Ansible reports `changed` for all four template items (it rewrites
`adminaddr`/`defaultdomain` with the source's newline) plus the two setup
tasks: `ok=3 changed=3`, exit 0. The recording is real ansible-core
2.21.6's own transcript (`bin/krikri-capture-case`).
