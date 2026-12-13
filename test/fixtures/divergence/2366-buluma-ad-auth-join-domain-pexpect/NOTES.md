# #2366 - buluma.ad_auth: "Join domain" reported krikri's own realm failure

- Issue: https://github.com/weirdbricks/krikri/issues/2366
- Role: `buluma.ad_auth` (round round29941500, rocky, cold+warm)
- Class: output gap - same task, different failure text and result
  (`990 B` ansible vs `486 B` krikri).

**What diverged.** The role's `Join domain` task is `ansible.builtin.expect`
running `realm join ...`. Real `expect.py` imports `pexpect` at MODULE level, so
on the round's Rocky target - which has no python3-pexpect, the role's own
install task being commented out - the module dies before any of its logic with
`missing_required_lib("pexpect")`:

```
[ERROR]: Task failed: Module failed: Failed to import the required Python
library (pexpect) on <HOST>'s Python /usr/bin/python3.12. ... on
ansible_python_interpreter: No module named 'pexpect'
fatal: [testhost]: FAILED! => {"changed": false, "msg": "Failed to import ..."}
```

krikri implements expect natively on its own pty layer and never imports
pexpect, so it ran the command and reported `realm: No such realm found`
(`changed: true`, `rc: 1`) - a different failure, and one the host never
actually reached.

**Fix.** `plugins/expect.cr` reproduces the gate at the point real runs it:
after `AnsibleModule()` (so after the check-mode gate and argspec validation)
and before the timeout conversion, the empty-command check, the creates/removes
skips or the spawn. The message comes from the shared
`Krikri.missing_python_library` / `Krikri.missing_required_lib_message`
(`src/krikri/plugin_helpers/python_lib_gate.cr`), the same helper xml's lxml and
seport's selinux gates use, with Python's own `ImportError` tail returned
separately as the `[ERROR]`-only detail - exactly where real's
`exception=PEXPECT_IMP_ERR` puts it.

The gate was dropped in #891 because the generator's podman pair installed
python3-pexpect on the real container only, so a probe of the krikri container
answered a question about a machine the reference ansible never ran on. The
pair installs it in BOTH containers now (`testing/podman-diff/run.sh`), and
real-host rounds compare two runs on ONE host, where the target's pexpect is
exactly what decides the outcome.

**Fixture.** The role's `Join domain` task verbatim in a one-task trimmed role
(the rest needs real AD infrastructure). The round's host characteristics:

- `environment: PYTHONPATH: {{ playbook_dir }}/poison` ships a stub `pexpect`
  that raises `ImportError`, so no module-process python can import it and real
  stops at the gate. krikri decides the gate in its own plugin process, so
  `env.txt` pins the same relative `PYTHONPATH` for the RUNNING engine.
- `inventory.ini` pins `ansible_python_interpreter=/usr/bin/python3` so the
  message's interpreter path is machine-independent; the machine name in it is
  normalized to `<HOST>` by `Krikri::DivergenceTranscript` (issue #2029's rule).

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6. Replayed without the plugin change, the same case fails
with krikri's `The command was not found or was not executable:
/usr/sbin/realm.` - the divergence this case pins.
