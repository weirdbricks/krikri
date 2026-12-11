# #2652 - lineinfile's diff payload under `--check`

- Issue: https://github.com/weirdbricks/krikri/issues/2652
- Module: `ansible.builtin.lineinfile`
- Class: output gap (registered result's `diff` shape and content text)

## What diverged

Two shapes of the same payload:

1. `present()`'s check-mode early exit. With `--check` and a destination that
   still does not exist (`create: true`, nothing written) real returns BEFORE
   `check_file_attrs` and hands back `diff` as that **single content dict**,
   not the usual `[content, file-attributes]` list:

   ```
    real:   "diff": {"before": "", "after": "alpha\n", ...}
    krikri: "diff": [{"before": "", "after": "alpha\n", ...}, {"before_header": "...(file attributes)", ...}]
   ```

2. An UNCHANGED task still carries the whole file text in the content entry's
   `before`/`after` under `--diff`. krikri gated the payload on `changed`, so
   an already-correct run reported `""`/`""` where real reports the file
   twice.

The mode-drift task pins the attributes entry under `--check` as well (real
records the pending change without applying it).

## Fixture

The round's own lineinfile row was the `meta: noop` warning of issue #1003
(fixed in 0.9.2524) and reproduces byte-identically on current main; these
shapes come from issue #2652's parity review of lineinfile's diff output and
check-mode verdict against real ansible-core 2.21.6.

`existing.txt` is a committed input at mode 0644 (the pending drift the
transcript pins is 0644 -> 0600); `created.txt` must NOT exist - the case's
own check-mode task is what stages it (and writes nothing) in the scratch
copy.

`expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`.
