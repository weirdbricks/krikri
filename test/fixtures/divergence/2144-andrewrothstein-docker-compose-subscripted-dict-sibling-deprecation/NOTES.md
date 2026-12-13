# 2144 - andrewrothstein.docker-compose: fact deprecation from an unselected dict member

- Issue: https://github.com/weirdbricks/krikri/issues/2144
- Role: `andrewrothstein.docker-compose` (rocky), round `round29935287`
- Evidence: `logs___1796114695/andrewrothstein_docker-compose/compare_cold.diff`

## What diverged

The role's `vars/main.yml` subscripts a role default:

```yaml
docker_compose_eff_install_dir: '{{ docker_compose_parent_install_dir[docker_compose_persona] }}/cli-plugins'
```

`docker_compose_parent_install_dir` (defaults/main.yml) holds two members, and
only the `sys` one is selected by `docker_compose_persona`. The `usr` member
is `'{{ ansible_env.HOME }}/.docker'`.

ansible-core 2.19+ keeps variable containers lazy: the subscript renders only
the member it reaches, so the `usr` member's own template never runs and
`ansible_env.HOME` is never read. krikri renders a whole container as soon as
an expression reads it, so that member rendered too and its top-level fact
read printed a second INJECT_FACTS_AS_VARS block, Origin'd at
`defaults/main.yml:8:8` - the block the round's PLAY RECAP diff shows as extra
(1201 B vs 732 B).

Real ansible still prints the block for a member the expression DOES reach
(live-verified against 2.21.6: `{{ d.usr }}` prints it at that member's own
line, `{{ d['sys'] }}` prints nothing) and for a whole-value read of the
container (printed at the first fact-reading member).

## Case

`playbook.yml` runs a copy of the role: its own `defaults/main.yml` and
`vars/main.yml` (the subscripting expression verbatim), with the `sys` install
root redirected into the case's scratch tree so the role's `mkdir` task -
whose `name:` is the value the subscript renders - runs unprivileged. The
role's `get_url` install is the real-host step and is left out; a second task
renders `docker_compose_os` in its `name:`, which is the `ansible_system` read
real does warn about. `expected.out` is `bin/krikri-capture-case`'s capture
from ansible-core 2.21.6.
