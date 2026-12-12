# #2602 - cpanm: an `executable:` path is used verbatim, not PATH-searched

- Issue: https://github.com/weirdbricks/krikri/issues/2602
- Playbook: `000016-multi-cpanm-happy` (krikri-playbook-generator)
- Class: behaviour (the version probe never ran, and the failure shape differed)

**What diverged.** krikri resolved every `executable:` value with
`command -v`, so a path that cannot be exec'd failed with
`Failed to find required executable "<path>" in paths: ...`. Real's
CmdRunner (`community.general.plugins.module_utils.cmd_runner`) skips the
search when the command is absolute or merely contains a `/`
(`os.path.isabs(_cmd) or "/" in _cmd`) and runs it as given: the
`--version` exec then raises OSError, which `run_command` reports as
`{"changed": false, "cmd": "<path> --version", "msg": "Error executing
command.", "rc": 2|13, "stdout": "", "stderr": "", ...}` with the
`[Errno 2|13] ...: b'<path>'` text composed into the `[ERROR]` line.

**Why a playbook hits it.** `executable:` is a path-typed option, so the
generator's happy-path value is one of its writable work paths
(`/tmp/kpg-work/outN.txt`) rather than a cpanm. Nothing about that value
is a real cpanm, and real never looks for one: it just tries to run it.
The corpus ships `kpg-work/out1.txt` as a plain non-executable file (the
EACCES half) and points the second task at a name that does not exist
(the ENOENT half), so the directory is the whole input.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6 + community.general 13.5.1; `inventory.ini` pins the
interpreter on a `[local]` host because the module executes.
