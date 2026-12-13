# #2104 - `command` fails on macOS with a local connection (Exec format error)

- Issue: https://github.com/weirdbricks/krikri/issues/2104
- Class: behavioural bug (ansible task ok, krikri task fatal `rc=8`)

**What diverged.** On a macOS controller (macOS 26.7, arm64) every
`ansible_connection=local` `command:` task failed with `rc=8` and empty output,
while `shell:` and real ansible-core's `command:` both ran the same programs:

```sh
echo "localhost ansible_connection=local" > i.ini
krikri  all -i i.ini -m command -a "echo hi"   # FAILED | rc=8
ansible all -i i.ini -m command -a "echo hi"   # CHANGED | rc=0 >> hi
krikri  all -i i.ini -m shell   -a "echo hi"   # CHANGED | rc=0 >> hi
```

In a playbook the failure was `[Errno 8] Exec format error: b"/bin/cat"`, the
same for `/usr/bin/true` and for `echo`.

**Why.** `RunCommandFailure.executable_format?` is a pre-check that answers
what `execve()` would say, so the `command` module can report ansible's
ENOEXEC shape (`rc: 8`, `msg: "Error executing command."`) instead of letting
Crystal's `Process.new` (which goes through `execvpe` and its glibc `/bin/sh`
fallback) run the file anyway. That predicate only knew the Linux shapes - a
`#!` script or an ELF matching this host - and it was applied on every
platform. On macOS every system binary is Mach-O, so *every* program was
declared unexecutable. `shell:` never takes this pre-check (it spawns
`/bin/sh -c`), which is why it was unaffected, and real ansible runs those
files because the macOS kernel does accept Mach-O.

**Fix.** The pre-check now answers the running kernel's shapes: the macOS
build (`flag?(:darwin)`) accepts a thin Mach-O (all four magic numbers) or a
universal ("fat") image with a sane slice count, and the Linux build keeps the
ELF class/machine check. `RunCommandFailure.exec_check`, used by `gem`, `npm`,
`pip` and `dnf5`, takes the same verdict. A universal binary's `CAFEBABE`
magic is also a Java class file's, so the slice count is sanity-checked rather
than the magic trusted alone.

**Fixture.** The issue's failing task (`command: echo hi`, which resolves to
`/bin/echo`) with an interpreter pin. The transcript is identical on Linux
(where both engines already ran it), so it replays on any host and pins the
macOS behaviour wherever the suite runs on a Mac.
