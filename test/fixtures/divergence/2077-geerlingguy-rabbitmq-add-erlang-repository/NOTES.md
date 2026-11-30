# #2077 - geerlingguy.rabbitmq: deb822_repository's python3-debian refusals

- Issue: https://github.com/weirdbricks/krikri/issues/2077
- Role: `geerlingguy.rabbitmq` (round round29933837, ubuntu, cold+warm)
- Class: output gap: the whole run matched except the text of the one
  failed task (500 vs 1060 bytes).

**What diverged.** The role's `Add Erlang repository` task is
`ansible.builtin.deb822_repository`, and the round's Ubuntu 24.04 host has
no python3-debian for the discovered `/usr/bin/python3.12` (nor for the
`/usr/bin/python3` / `/usr/bin/python` interpreters real's respawn probe
falls back to). Real's module-level `from debian.deb822 import Deb822`
therefore fails, and the module's ladder ends on
`python3-debian is not installed, and install_python_debian is False`.
krikri's plugin reproduced only the ladder's LAST arm
(`missing_required_lib`, "Failed to import the required Python library
(python3-debian) on <host>'s Python /usr/bin/python3.12 ...") and printed
it with the ImportError as `[ERROR]` detail, which real never reaches.

**Fix.** `plugins/deb822_repository.cr`'s gate now walks the ladder real
does: the import runs under the module's own interpreter (the task's
`ansible_python_interpreter` pin, else discovery); a failure then probes
`/usr/bin/python3` and `/usr/bin/python` (real's hardcoded
`probe_interpreters_for_module(['/usr/bin/python3', '/usr/bin/python'],
'debian')`, which also imports `ansible.module_utils.basic`) and carries
on when one of them has the bindings, exactly as real's respawn does;
only when none does does it refuse, in real's order: the check-mode
refusal, `install_python_debian is False` (the default), the
`apt update` + `apt install python3-debian -y -q` auto-install, and
finally `missing_required_lib`. `Krikri.missing_python_library` also
takes the module's interpreter now, so a task whose pinned interpreter
lacks the library is not judged by a different discovered one.

**Fixture.** The role's `tasks/setup-Debian.yml` failing task verbatim
(`Add Erlang repository`), with the role's `erlang_apt_repository` /
`erlang_apt_gpg_url` defaults resolved for the round's noble host and the
fact-templated `suites:` pinned to `noble`.

- the play's `environment: PYTHONPATH: {{ playbook_dir }}/poison` ships a
  stub `debian` package that raises `ImportError`, so neither the module's
  interpreter nor the respawn probe can import the real bindings - which
  is what puts real on the `install_python_debian is False` arm instead of
  respawning under this box's `/usr/bin/python3.13` (which does have
  python3-debian).
- `env.txt` pins the same relative `PYTHONPATH` on the *running* engine,
  because krikri walks the gate in its own plugin process rather than in a
  module process; a play-level `environment:` never reaches it.
- `inventory.ini` pins `ansible_python_interpreter=/usr/bin/python3` so
  neither engine prints the unmatchable interpreter-discovery warning.

No host mutation: the gate fails the task before any `.sources` file or
keyring is written, in both engines.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.
