# #2652 - lineinfile's file-attributes diff entry is empty without `--diff`

- Issue: https://github.com/weirdbricks/krikri/issues/2652
- Module: `ansible.builtin.lineinfile`
- Class: output gap (registered result's `diff` payload)

## What diverged

Real lineinfile always returns its `diff` as a two-entry list - a content
entry and a file-attributes entry - and
`set_fs_attributes_if_different(file_args, False, diff=attr_diff)` fills the
attributes entry's `before`/`after` whenever an owner/group/mode/secontext/
attributes value differs, **`--diff` or not**. Only the CONTENT entry's
`before`/`after` text is gated on `module._diff`.

krikri computed the whole payload under `if changed && @diff_mode`, so every
run without `--diff` reported a mode-only change as `changed: true` with an
empty attributes entry:

```
 krikri: "diff": [{"before": "", "after": "", ...},
                  {"before_header": "...(file attributes)", ...}]
 real:   "diff": [{"before": "", "after": "", ...},
                  {"before": {"mode": "0640"}, "after": {"mode": "0600"}, ...}]
```

The same gate also dropped the content text of an UNCHANGED `--diff` run
(pinned by `2652-lineinfile-check-mode-created-diff`), where real reports the
whole file twice.

## Fixture

No kpg round row carries this shape - the round's only lineinfile row
(`kpg___1794161922`, playbook `000034-multi-lineinfile-chaos.yml`,
signature `ef4f12b2cd55`) was the `meta: noop` "does not support when
conditional" warning filed as issue #1003 and fixed in 0.9.2524; that
playbook replays byte-identically on current main. These cases come from the
issue's own parity review of lineinfile's `diff` output shape (backrefs/
regexp semantics, firstmatch, the trailing-newline `line`, create/mode/owner,
the check-mode changed verdict, the diff payload and the directory-path
failure all A/B'd against real ansible-core 2.21.6).

The seed copies give every target a mode the transcript can pin regardless of
the recording host's umask; nothing here depends on the recording user's
identity.

`expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`.
