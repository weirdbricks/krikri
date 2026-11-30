# #2079 - geerlingguy.rabbitmq: deb822_repository's python3-debian check-mode refusal

- Issue: https://github.com/weirdbricks/krikri/issues/2079
- Role: `geerlingguy.rabbitmq` (round round29933837, ubuntu, check phase)
- Class: output gap: the whole run matched except the text of the one
  failed task (604 vs 1060 bytes).

**What diverged.** The role's `Add Erlang repository` task is
`ansible.builtin.deb822_repository`, run by the round's `--check` pass on an
Ubuntu 24.04 host with no python3-debian for `/usr/bin/python3.12` (nor for
the `/usr/bin/python3` / `/usr/bin/python` interpreters real's respawn probe
falls back to). Real's module walks its dependency ladder and, in check
mode, refuses before any auto-install with
`python3-debian must be installed to use check mode. If run with
install_python_debian, this module can auto-install it.` krikri's plugin
reproduced only the ladder's LAST arm (`missing_required_lib`, "Failed to
import the required Python library (python3-debian) ...") and printed it
without the ImportError that real carries as `[ERROR]` detail.

**Fix.** `plugins/deb822_repository.cr`'s gate walks real's ladder, whose
check-mode arm returns that refusal before `install_python_debian` is
consulted (an auto-install would itself be a change). Landed with #2077;
this case pins the check-mode arm, which that issue's non-`--check` case
does not reach.

**Fixture.** The role's `tasks/setup-Debian.yml` failing task verbatim
(`Add Erlang repository`), with the role's `erlang_apt_repository` /
`erlang_apt_gpg_url` defaults resolved for the round's noble host and the
fact-templated `suites:` pinned to `noble`, plus `flags.txt`'s `--check`.

- the play's `environment: PYTHONPATH: {{ playbook_dir }}/poison` ships a
  stub `debian` package that raises `ImportError`, so neither the module's
  interpreter nor the respawn probe can import the real bindings - which
  is what puts real on the check-mode arm instead of respawning under this
  box's `/usr/bin/python3.13` (which does have python3-debian).
- `env.txt` pins the same relative `PYTHONPATH` on the *running* engine,
  because krikri walks the gate in its own plugin process rather than in a
  module process; a play-level `environment:` never reaches it.
- `inventory.ini` pins `ansible_python_interpreter=/usr/bin/python3` so
  neither engine prints the unmatchable interpreter-discovery warning.

No host mutation: the gate fails the task before any `.sources` file or
keyring is written, in both engines.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.
