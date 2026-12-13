# #2029 - ANXS.postgresql: the unusable-apt warning package_facts never printed

- Issue: https://github.com/weirdbricks/krikri/issues/2029
- Role: `ANXS.postgresql` (round round29932459, rocky, cold+warm)
- Class: output gap (line-warning): every line of the run matched except one
  trailing `[WARNING]:` that real ansible printed after the PLAY RECAP and
  krikri did not (2122 vs 1726 bytes).

**What diverged.** The role's third task is `ansible.builtin.package_facts:
manager: apt`, and its Rocky 9 target has no python3-apt (and no apt CLI).
Real's apt manager is a `RespawningLibMgr`, so `is_available(handle_exceptions=
false)` raises `missing_required_lib("apt")`, and `package_facts.py` turns that
into `module.warn('Requested package manager apt was not usable by this
module: ...')` because `apt` is literally in the requested `manager` list. The
task then fails the found==0 path - which krikri reproduced byte for byte - but
krikri's apt gatherer silently yielded nothing, so the warning line was missing
and the transcript was short by exactly that line.

**Fix.** `plugins/package_facts.cr` now mirrors the rpm branch for apt: when no
candidate python can import python3-apt and `apt` was requested by name, it
attaches real's warning. The text is `missing_required_lib("apt")` as the module
process would build it (the task's interpreter pin, else discovery, for
`sys.executable`), prefixed with `Found executable at <path>. ` whenever one of
real's `APT.CLI_BINARIES` (apt/apt-get/aptitude) is on the module's PATH -
`RespawningLibMgr` raises from inside that probe loop.

**Fixture.** The role's failing task verbatim (`tasks/main.yml:33`), with the
round's host characteristics supplied by the play:

- `environment: PYTHONPATH: {{ playbook_dir }}/poison` ships a stub `apt`
  module that raises `ImportError`, so no module-process python can import the
  real bindings (the respawn probe under `/usr/bin/python3` inherits it too, so
  real never respawns).
- `environment: PATH: {{ playbook_dir }}/no-apt-bin` (a directory that does not
  exist) keeps `get_bin_path` from finding apt/apt-get/aptitude, which is what
  picks real's bare missing-library text over the `Found executable at ...`
  variant the round's host would also have produced if it had the CLI.
- `env.txt` pins the same relative `PYTHONPATH` on the *running* engine,
  because krikri decides apt availability in its own plugin process rather than
  in a module process; a play-level `environment:` never reaches it.

`inventory.ini` pins `ansible_python_interpreter=/usr/bin/python3` so neither
engine prints the unmatchable interpreter-discovery warning and the message's
`sys.executable` is machine-independent. The machine name in that message is
normalized to `<HOST>` by `Krikri::DivergenceTranscript` (issue #2029 is the
first case whose transcript cannot avoid it).

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.
