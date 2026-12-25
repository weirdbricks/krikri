# #3543 - templated inventory ansible_host not expanded for the connection

- Issue: https://github.com/weirdbricks/krikri/issues/3543
- Modules: `ansible.builtin.ping` (connection resolution)
- Class: behaviour (SSH dialed the inventory hostname instead of the env-provided address)

**What diverged.** An inventory host var templated with
`lookup('env', ...)` (`ansible_host: "{{ lookup('env', 'OPS_NODE_IP') }}"`)
was never expanded by krikri-playbook: the play-start plugin-upload
pre-pass resolves connection vars through
`ConnectionSettings.resolve_play` before any task's vars context exists,
and `string_var`/`port_var` reject any value still carrying `{{`/`{%`,
so the connection fell back to the inventory hostname (`Could not
resolve hostname dirless-ops`) instead of dialing the env-provided
address. Real ansible-core 2.21.6 renders the lookup and dials
`127.0.0.1:39124`. `resolve_play` now renders each templated
connection key (per-key, strict for password keys like the task path)
before resolving, matching the executor's `build_vars_context` pass.

**Fixture.** The issue's minimal repro: a ping against a host whose
`ansible_host` is `lookup('env', 'OPS_NODE_IP')` with `env.txt` pinning
`OPS_NODE_IP=127.0.0.1`; port 39124 refuses on both engines. Note the
remaining edge: an unset env var renders to `""`, which krikri treats
as unset and falls back to the inventory hostname, where real reports
`hostname contains invalid characters`. `expected.out` was captured
from real ansible-core 2.21.6 with `bin/krikri-capture-case`.

Adaptation: the harness always passes `-c local`, which ansible's
inventory `ansible_connection: ssh` outranks; `ansible_ssh_executable`
points at the `always-fail` stub (the 1681/1687 pattern) so the dial
fails deterministically with the same ssh wording instead of depending
on a real refused port, and the interpreter is pinned to keep
discovery noise out. `--check` is not used: the stub fails the
connection before check mode matters.
