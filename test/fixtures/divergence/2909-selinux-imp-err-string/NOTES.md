# #2909 - the libselinux gate printed the ImportError tail (and the msg twice)

- Issue: https://github.com/weirdbricks/krikri/issues/2909
- Role: `thbe.rhel` (round `logs___1797303814/thbe_rhel`), filed as #2887
- Class: error-output composition - the `[ERROR]` header line only; the fatal
  JSON, registered result, exit code and recap counters already matched.

**What diverged.** The role's `Set SELinux into permissive mode` task is
`ansible.posix.selinux` on a target whose Python has no libselinux bindings.
Real's `selinux.py` sets `SELINUX_IMP_ERR = traceback.format_exc()`, a
traceback STRING, and passes it as `exception=` to `fail_json`. Real's display
hides a string exception from the `[ERROR]` header (only an exception OBJECT
composes `<msg>: <str(exc)>`), so the header carries the bare
`missing_required_lib` msg:

```
[ERROR]: Task failed: Module failed: Failed to import the required Python
library (libselinux-python) on <HOST>'s Python /usr/bin/python3. ... on
ansible_python_interpreter
```

krikri built `<msg>: <ImportError tail>` and forwarded it through the result's
`exception` extra, which ResultDisplay concatenated on top of the msg: the
header printed the whole message twice and then `No module named 'selinux'`.

**Fix.** `plugins/selinux.cr` returns the gate failure with `msg` only - no
`exception` detail, since real never shows the string-shaped traceback. The
registered result keeps base_plugin's `(traceback unavailable)` placeholder,
exactly where real puts it. The exception-OBJECT composition (#384) is
untouched: expect/pip/deb822 pass Python exception objects, so their tails are
real and stay.

**Fixture.** The issue's failing task, adapted only to run against localhost.
`playbook.yml` and `env.txt` put a stub `selinux` that raises `ImportError` on
PYTHONPATH, so no interpreter - including the system pythons real's respawn
probe tries - can import it, which is the bare-Ubuntu state the round's host
was in. `inventory.ini` pins the interpreter so the message's path is
machine-independent, and the machine name is normalized to `<HOST>` by
`Krikri::DivergenceTranscript` (issue #2029's rule).

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6. Replayed without the plugin change, the header repeats
the message and appends `No module named 'selinux'`.
