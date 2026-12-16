# estenrye.cis_ubuntu_2004: a modprobe task in check mode

- issue: #2277
- role: estenrye.cis_ubuntu_2004 (ubuntu)
- round: round29938221 (krikri 0.9.3420, commit 68514b5186b1)
- phase: check (`--check`)
- task: `1.1.1.6 | Ensure mounting of squashfs filesystems is disabled
  (Manual) | remove squashfs kernel module`, the role's
  `roles/estenrye.cis_ubuntu_2004/tasks/section_01.yml:135`
- divergence:

  ```
  ansible: [ERROR]: Task failed: Module failed: modprobe: FATAL: Module squashfs is builtin.
  krikri:  changed: [localhost]
  ```

  ansible failed the task and stopped the play there, so the round's whole
  remaining play (blocks 21+ of the check phase) never ran on its side.

- round versions: krikri 0.9.3420, ansible-playbook [core 2.21.6]

## What diverged

`community.general.modprobe` declares full check-mode support, and real
ansible there does not skip the work: modprobe.py adds modprobe's own dry-run
flag and still runs the command, failing the task with the command's stderr
when it exits non-zero.

- `unload_module()`: `command = [modprobe_bin, "-r", name]`, then
  `command.append("-n")` when check mode.
- `load_module()`: `command = [modprobe_bin]`, then `command.append("-n")`
  when check mode, then extend with the module name and the shlex-split
  `params:`.

The role's rule 1.1.1.6 reaches the unload half, because `module_loaded()`
counts a module listed in `/lib/modules/<release>/modules.builtin` as loaded -
squashfs is builtin in the round host's kernel - and `modprobe -r -n
squashfs` then exits 1 with `modprobe: FATAL: Module squashfs is builtin.`
krikri's plugin answered `changed` for both states without running anything.

## Corpus fit

`expected.out` is a fresh capture of `playbook.yml` from real ansible-core
2.21.6 over this directory. `<WORK>` stands in for the case's scratch
directory.

Adaptations, all of them about running the role's task on any host:

- the role's task name is verbatim and the play is the adaptation (a
  localhost play with the failing task in it), but `state:` is **present**,
  not absent. The unload half can only diverge on a host whose kernel reports
  the module as loaded or builtin - `module_loaded()` reads `/proc/modules`
  and `modules.builtin` before modprobe is ever invoked, so no playbook input
  can reach `unload_module()` on an arbitrary machine. The load half runs
  `load_module()`'s command unconditionally, so it pins the same defect
  (check mode must run the dry run and fail with it) portably. The unload
  half - both the `-r <name> -n` argv and the failure result shape - is
  pinned in-process by `test/integration/modprobe_test.cr`; the exact
  transcript in the round is not replayable here for the same reason.
- `pathbin/modprobe` is a stand-in binary whose refusal is deliberately not
  real modprobe wording: a real refusal depends on the kernel. What the case
  pins is that the dry run was run at all, which is what krikri skipped.
  The `environment:` PATH also keeps the module's binary lookup on the case's
  own shim instead of whatever the host ships (get_bin_path reads the MODULE
  process's PATH).
- `inventory.ini` pins the interpreter on the `[local]` host, the only
  spelling both engines read alike.

Capture it with:

    bin/krikri-capture-case test/fixtures/divergence/2277-modprobe-check-mode-runs-dry-run

**Host independence (#2950).** The module name is not `squashfs`:
`module_loaded()` answers from the running kernel, and on a host that already
has squashfs loaded (GitHub's runners) both engines report `ok` without
running modprobe at all. `expected.out` re-recorded.
