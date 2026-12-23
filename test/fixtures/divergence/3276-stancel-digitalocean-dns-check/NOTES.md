# #3276 - stancel.add_digitalocean_dns_entries: digital_ocean_domain check mode

- Issue: https://github.com/weirdbricks/krikri/issues/3276
- Role: stancel.add_digitalocean_dns_entries (ubuntu, round `logs___1798051703/stancel_add_digitalocean_dns_entries`)
- Phase: check (`--check`)
- Tasks: `Register DNS Entry for {{ add_digitalocean_dns_entries_server_fqdn }}`
  and `Register DNS Entry for www.{{ add_digitalocean_dns_entries_server_fqdn }}`
- Divergence: krikri's transcript carried two extra lines after the recap,
  one `uses unimplemented plugin: digital_ocean_domain` per DNS task, and the
  run exited 4 where ansible exited 0. Every task line and the recap counters
  already matched.

## What diverged

The role's two `digital_ocean_domain` tasks resolve through ansible-core's
builtin-runtime redirect to `community.digitalocean.digital_ocean_domain`,
which krikri has not ported, so they took the unavailable-module path. Under
`--check`, real ansible skips them because the pinned community.digitalocean
module builds its `AnsibleModule` without `supports_check_mode=True` - real
does no work either and keeps exit 0.

The fix adds both spellings (`digital_ocean_domain` and
`community.digitalocean.digital_ocean_domain`) to
`UNAVAILABLE_MODULES_WITHOUT_CHECK_MODE`, so under `--check` the tasks stay
silent and the run exits 0; outside `--check` the exit-4 accounting is
unchanged.

## Case adaptations

- `playbook.yml` is the play krikri-role-tester runs for the role, adapted to
  localhost. `roles/stancel.add_digitalocean_dns_entries/` carries the role's
  `defaults/main.yml` and `vars/main.yml` verbatim; `tasks/main.yml` keeps the
  block with the two failing tasks and drops the debug task (whose message
  prints the host's own IPv4 address) and the unused second block.
- `env.txt` disables deprecation warnings because the unported module's
  payload imports `to_text` from the deprecated `ansible.module_utils._text`
  shim, whose warning krikri does not model here; same mechanism as case
  1744.
- `flags.txt` pins `--check`; `inventory.ini` pins the interpreter on the
  `[local]` host.
- `expected.out` is a real ansible-core 2.21.6 transcript captured with
  `bin/krikri-capture-case` (exit 0).
