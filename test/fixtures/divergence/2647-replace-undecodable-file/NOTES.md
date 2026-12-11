# #2647 - replace reads the file with the codec's STRICT decoder

- Issue: https://github.com/weirdbricks/krikri/issues/2647
- Module: `ansible.builtin.replace`
- Class: module-crash vs silent rewrite (undecodable file bytes)

## What diverged

`replace.py`'s only read is `open(path, 'r', encoding=encoding)`, i.e. the
codec's strict error handler. Its `except OSError` cannot catch the resulting
`UnicodeDecodeError` (a `ValueError`), so the exception reaches
`AnsibleModule`'s top-level handler and the task ends as a module crash:

```
 real:   "Task failed: Module failed: 'utf-8' codec can't decode byte 0xe9
          in position 3: invalid continuation byte"
 krikri: changed, "1 replacements made"      (file rewritten)
```

The `errors='surrogate_or_strict'` spellings at the top of `main()` apply to
the PARAMETERS (`after`/`before`/`regexp`/`replace`), never to the file, so
this engine's surrogateescape twins let it rewrite a file real Ansible
refuses to touch. Found by this issue's replace parity review against
ansible-core 2.21.6; the fix reads through the shared `TextFileIO` codec layer
(the same one lineinfile/blockinfile read through) and crashes with CPython's
own wording.

The second task pins the other half of the contract: `encoding: latin-1`
decodes the same byte, substitutes, and writes it back unchanged.

## Fixture

`undecodable.bin` is a committed input holding `caf<0xe9> done\nsecond
line\n`; the case's own `check_mode: false` copy seeds the working file from
it with an explicit `mode: '0644'`, so neither the content nor the transcript
depends on the recording host.

`expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`.
