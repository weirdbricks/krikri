# #2427 - andrewrothstein.sshd: sshd_config.j2's membership test over a null default

- issue: #2427 (https://github.com/weirdbricks/krikri/issues/2427)
- role: andrewrothstein.sshd (ubuntu, round `logs___1796634152/andrewrothstein_sshd`)
- phase: cold and warm (both `compare_cold.diff` / `compare_warm.diff`)
- task: `roles/andrewrothstein.sshd/tasks/main.yml:20`
  (`Templatize sshd_config`)
- divergence: both engines fail the task, with different wording:
  ansible `Task failed: Error rendering template: argument of type 'NoneType'
  is not iterable` (crash shape: a `<<< caused by >>>` stanza pointing at the
  template file); krikri `Task failed: Failed to render template: line 0:
  argument of type Nil is not iterable`.

## What diverged

The role's default `sshd_config:` is a block of commented-out example lines,
so it loads as None, and the first test in `templates/sshd_config.j2` is
`{% if 'Port' in sshd_config -%}`. Python's containment raises
`argument of type 'NoneType' is not iterable`, which real's Jinja layer lets
unwind out of the template action plugin UNCAUGHT - the same crash shape as
the `{% for %}` over a null default (issue #274): the `[ERROR]` header, the
fatal `msg`, and a `<<< caused by >>>` stanza whose `Origin:` is the template
FILE (path only, no line/column).

Krikri's engine raises the same TypeError with a Crystal class name
(`argument of type Nil is not iterable`), which the template action plugin did
not recognize as a type-error shape at all, so it fell through to its generic
`Failed to render template: line 0: ...` wording.

## Corpus fit

`expected.out` is the full transcript of this case's `playbook.yml`, captured
from pinned real ansible-core 2.21.6 with
`bin/krikri-capture-case test/fixtures/divergence/2427-andrewrothstein-sshd-sshd-config-membership`.

`playbook.yml` is the round's task copied verbatim (`become:` and the
`with_items` item included, `notify:` dropped with the handler it would have
called - the render fails long before any change could notify it), with the
two role defaults it reads pinned inline: `sshd_config:` (null, exactly as the
role's `defaults/main.yml` loads it) and `sshd_privilege_escalation: true`.
`templates/sshd_config.j2` is the role's own template, byte for byte.

The `become:`/`dest: /etc/ssh/...` pair never comes into play: the render
fails on the controller before the task is escalated or anything is written.
