# #2609 - parted divergences: argument-spec defaults, empty strings, resize math

- Issue: https://github.com/weirdbricks/krikri/issues/2609
- Class: behaviour / structured output (module control flow)
- Target: ansible-core 2.21.6 + community.general 12.5.0 (the pinned snapshot;
  `data/argspecs.json` and `src/krikri/collection_runtime_data.cr` both pin
  parted to that release)

**What diverged.** The plugin was reviewed against the pinned 12.5.0
`parted.py` and A/B-tested with a PATH-resolved fake `parted` (identical
machine-readable output for both engines, no block device touched). Seven
behaviours differed; each task below pins one:

1. **The default state.** The argument_spec default is `info`; the plugin
   fell back to `present`. A task with only `device:` therefore read the
   disk on real and tried to create a partition on krikri. Fixed.
2. **`flags: []`.** Python's `if flags:` is false for an empty list, so real
   takes no action. krikri's `if flags` is only a nil test (an empty
   Crystal array is truthy) and went on to `set ... off` every current flag.
   Fixed with an emptiness test.
3. **`flags: ""`** is ONE empty flag in real (Ansible's `check_type_list`
   splits a string on `","`, no trimming, no empty-member removal), which
   produces `set 1 "" on` plus `set 1 <current> off`. krikri dropped it.
   `flags: "lvm boot"` likewise stays one flag; krikri split on whitespace.
   Fixed by mirroring `check_type_list` exactly. A `flags: ~` (explicit
   null) stays "no flags", which the old code also got wrong by turning
   every current flag off.
4. **`fs_type: ""`** and **`name: ""`**: real tests both with `is not
   None`, so an empty string still reaches `mkpart` (as an empty fs-type
   argument) and still emits `name <n> ""`. krikri mapped empty to nil and
   skipped both. Fixed; only an absent/explicitly-null value is None now.
5. **`parted --version`** is probed by real's `check_parted_label` at the
   start of every `get_device_info`, and by `parted()` for every script -
   even in check mode. krikri only probed it before a script run and
   cached the result, so a broken/unparseable `--version` failed a real
   `state: info` task while krikri succeeded. Fixed (probe per call, no
   cache, probe before the check-mode guard).
6. **The `run_command` environment.** Real sets
   `run_command_environ_update = {LANG, LC_ALL, LC_MESSAGES, LC_CTYPE} = C`,
   so parted's machine-readable output can never come back translated.
   krikri inherited the controller/task environment. Fixed by pinning the
   same quartet on every parted invocation.
7. **The resize comparison.** Real truncates the disk size to an int and the
   percentage result to an int before converting to bytes
   (`int((int(size) * pct) / 100)`), and `convert_to_bytes` uses different
   SI/IEC exponents (SI `1000**index`, IEC `1024**(index+1)`). krikri kept
   the float and added one to the SI exponent, reporting `resizepart` where
   real saw the current end already matching. Fixed.

**Fixture.** One playbook of localhost tasks, all against `fakebin/parted`
(PATH-resolved through the play's `environment:`): a boot-flagged msdos
disk, a gpt disk with a named partition, and two tiny disks whose ends make
the percentage/SI-vs-IEC comparisons land exactly on equal. The final
`command: cat` dumps every fake invocation (argv plus the locale env), so
the version-probe order/count and the `LC_*` env are compared too.
`env.txt` pins `ANSIBLE_COLLECTIONS_PATH=envcoll`, whose
`community.general` tree ships the 12.5.0 `parted.py` + MANIFEST: this
box's bundled collection is 13.5.1, whose parted has the 13.x-only
`unit_preserve_case` option and `type=<hex>` flag filtering - both out of
scope for the pinned release (the same pattern as cases 2661/2641/2635).
`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.

**Not reproducible here / left alone.**

- A missing `parted` binary cannot be pinned on this box: get_bin_path
  appends `/sbin`, `/usr/sbin`, `/usr/local/sbin` when they exist, and this
  host has a real parted in one of them, so both engines find it anyway.
- parted < 3.1's `get_unlabeled_device_info` (the `/sys/block` path) is
  still not modeled; that path needs a real block device and a pre-3.1
  parted, so it belongs to a future live round.
- The 13.x-only `type=<hex>` flag filtering and `unit_preserve_case` are
  deliberately absent: krikri's pinned collection is 12.5.0, where neither
  exists (real 12.5.0 rejects `unit_preserve_case` as an unsupported
  parameter, which krikri's argspec snapshot already does).
