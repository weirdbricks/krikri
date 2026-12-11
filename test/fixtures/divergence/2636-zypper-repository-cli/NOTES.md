# #2636 - kpg zypper_repository on a host that HAS zypper

- Issue: https://github.com/weirdbricks/krikri/issues/2636
- Rows: `kpg___1795419334` (`state:558ffe8e7e60`, issue #1710) and its
  `-check` sibling (`check-mode:602327d1b8c4`, issue #1717) - a host without
  zypper is covered by `2636-zypper-repository-probe` and
  `2636-zypper-repository-check-mode`
- Class: behaviour / structured output - the work the module does behind its
  `get_bin_path("zypper", required=True)` probe

**What this pins.** Real's `community.general.zypper_repository` is a thin
driver over five `zypper` invocations plus a configparser read of `.repo`
files, so a fake `zypper` on the task's PATH exercises the entire module
against real ansible with no SUSE host, package manager or network:

| invocation | what the case pins |
| --- | --- |
| `zypper --version` | the version `LooseVersion` gate behind `--priority`/`--gpgcheck` |
| `zypper --quiet --non-interactive --xmlout repos` | idempotency: no repos (rc 6), one match, one non-match, two matches |
| `zypper ... addrepo --check ...` | the full argv (`--name`/`--priority`/`--disable`/`--no-gpgcheck`/`--refresh`/url/alias) |
| `zypper ... removerepo <shortname-or-url>` | both removal call sites (a conflicting repo, and `state=absent`) |
| `zypper ... [--gpg-auto-import-keys] refresh --force [-r <name>]` | `runrefresh`, `repo=*`, and the `.repo` gpgkey-implies-auto-import path |

`fakebin/zypper` appends every invocation to `fakebin/zypper-argv.log` with
each argv element bracketed (so `--name "python devel"` stays two elements),
and the last tasks `cat` that log and dump it - that is the argv pin. The
scenario for each task comes from its own `environment:`
(`KRIKRI_ZIPPER_REPOS`, `KRIKRI_ZIPPER_ADDREPO_RC`, `KRIKRI_ZIPPER_REFRESH_RC`,
`KRIKRI_ZIPPER_VERSION`), and `fakebin/repos-*.xml` are the `--xmlout repos`
bodies. Nothing is written outside the case's own scratch tree; the module's
calls only ever hit the fake.

Result shapes pinned: `exit_json(changed=..., repodata=..., state=...)` with
`repodata`'s own key order and its Python types (`priority` is an int, the
rest strings, absent options `None`); `exit_json(changed=False,
runrefresh=True)` for `repo=*`; the module's own guard messages
(`state=present requires repo`, `Alias or repo parameter required when
state=absent`, `Incompatible option: 'name'...`, `Name required when adding
non-repo files.`, the three `.repo` failures, and the Python-`repr`'d
`More than one repo matched ...`); `Zypper failed with rc N` with its
stdout/stderr/`*_lines`; `run_command(check_rc=True)`'s `cmd`/`rc`/`stderr`
failure; and the two `module.warn` texts an old zypper produces (which also
reach stderr as `[WARNING]` lines).

**Fixture.** Task arguments are the kpg-playbook generator's
zypper_repository shapes; the generator's `delegate_to`/`delegate_facts`/
`when`/handler scaffolding is dropped. `python.repo`, `broken.repo` and
`nobaseurl.repo` are the `.repo` inputs, addressed with `{{ playbook_dir }}`
so the module reads them from the case's own scratch copy.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.
