# #2631 - kpg rabbitmq_plugin: the work the module does behind its probe

- Issue: https://github.com/weirdbricks/krikri/issues/2631
- Rows: `kpg___1795491005` / `kpg___1795491005-check`, playbook
  `000027-multi-rabbitmq_plugin-happy.yml` (signatures `9fad5744b3ad` and
  `69ca14abda7a`)
- Class: behaviour / structured output - the module body, not its arguments
  or its `get_bin_path("rabbitmq-plugins", required=True)` probe (a host
  without RabbitMQ is `2228-mrlesmithjr-rabbitmq-install-plugins`)

**What the rows were.** The kpg rows alone prove nothing about this module:
`triage_group` files them under `kpg:rabbitmq_plugin` because the row's
module column is the playbook's LEAD module, and every diff in the
regenerated playbook is unrelated (the generator's `ansible_delegated_vars`
probe, issue #2660, plus local-run-only noise from a missing
`/opt/kpg-fixtures`). What the rows did surface is that
`community.rabbitmq.rabbitmq_plugin` was a PROBE-ONLY port: it reproduced the
missing-executable failure and answered a plain `ok` to everything else.

**What diverged.** On any host that HAS `rabbitmq-plugins`, real (1.6.0):

```
TASK [enable one plugin and disable another] ***********************************
changed: [localhost]
```

krikri on main before the fix:

```
TASK [enable one plugin and disable another] ***********************************
ok: [localhost]
```

and not one `rabbitmq-plugins` invocation was made, where real runs
`list -E -m`, then `disable --<broker_state> <name>` for every enabled plugin
the names list leaves out, then `enable --<broker_state> <name>` for every
name not enabled yet - reporting `changed`, `enabled` and `disabled`. Under
`--check` real still runs the listing (`get_all` passes
`force_exec_in_check_mode=True`) and reports what it WOULD change, so the
probe-only port diverged there too, even on a host with no broker change at
all.

**Fixture.** A fake `rabbitmq-plugins` (see `fakebin/rabbitmq-plugins`) on
each task's PATH is the whole module: `list -E -m` prints the enabled list
the task's `environment:` asks for, `enable`/`disable` exit 0 or a chosen
non-zero code. Every invocation is appended to `argv.log` with each argv
element bracketed (so an empty plugin name stays visible as `[]` and a name
with a leading space as `[ x]`), and the last task `cat`s it - that is the
argv pin.

The tasks pin:

| shape | what it pins |
| --- | --- |
| default state | disable-then-enable order, `enabled`/`disabled` lists, `changed` |
| `new_only: true` | the disable pass is skipped entirely |
| `state: disabled` | only listed names are disabled (no `" "` guard there) |
| detail line / blank line / no trailing newline | `get_all`'s parse: a line with a space is never disabled by the enable pass, a blank line ENDS the listing |
| `broker_state: offline` | `--offline` in the argv |
| `names: 'a, b,'` | Python's `str.split(',')` keeps the space and the trailing empty member (an empty plugin name is enabled) |
| `name:` alias | alias resolution |
| `state:` null | the choices wording for a null value of a DEFAULTED option (`got: `, not `got: None`) |
| missing `names:` | the required check |
| `enable`/`disable`/`list` rc != 0 | `run_command(check_rc=True)`: `msg` from stderr, `cmd`/`rc`/`stdout`/`stderr` and the `*_lines` |
| `prefix:` with `bin/`, `sbin/` | the prefix binary is run verbatim, PATH is never consulted |
| `prefix:` with `bin/` but no binary | `run_command`'s OSError branch (`Error executing command.`, rc 2) |
| `prefix:` with neither | the module's own `No binary folder in prefix ...` |
| no prefix, no binary on PATH | `get_bin_path(required=True)`'s message |

`2631-rabbitmq-plugin-check-mode` replays the same module under `--check`
(its `flags.txt`): only the listing runs there, so a task whose `enable`
would fail SUCCEEDS under check mode while a failing listing still fails.
That case reads the invocation log with `ansible.builtin.slurp` because
`command` skips itself under `--check`.

**Collection release.** The module is community.rabbitmq 1.6.0, krikri's pin
(`src/krikri/collection_runtime_data.cr`). The recording needs that release
installed (`ansible-galaxy collection install community.rabbitmq:1.6.0`);
unlike the `envcoll` cases the module's own text carries nothing
release-specific, so no copy is shipped.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.

**Engine-side fix in the same commit.** A null value for a choices option
with a spec default (`state:` with `default: enabled`) reported
`got: None` where real reports `got: ` - Ansible's `check_type_str` turns
None into `""` before `_validate_argument_values` sees it, and only skips
that conversion when the option is neither required nor defaulted (which is
why a defaultless `state:`, issue #2538's dnf case, really does print
`None`). `ArgspecValidator` now follows the same split.
