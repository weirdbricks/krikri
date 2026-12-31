# #3816 - comment filter silently ignores extra positional arguments

- Issue: https://github.com/weirdbricks/krikri/issues/3816
- Module: `ansible.builtin.debug` (templating `ansible.builtin.comment`)
- Class: behaviour (extra positionals accepted)

## What diverged

Real's `comment(text, style='plain', **kw)` binds at most two positional
arguments, so CPython rejects a third with a TypeError before the filter body
runs. krikri only read `args[0]` and ignored everything after it:

```
 real 2.21.6 and krikri-before:
 {{ 'a' | comment('c', 'x', 'y') }}
   -> real:   comment() takes from 1 to 2 positional arguments but 4 were given
   -> krikri: "//\n// a\n//"   (silently used style 'c', dropped 'x' and 'y')
```

The fix rejects positional arguments beyond `style` with the same
`takes from 1 to 2 positional arguments` error, counting the piped value as
the first positional.

## Fixture

The issue's minimal `ansible_connection=local` playbook, verbatim. The task
fails during argument templating, before the debug module runs, so no module
execution or interpreter discovery is involved.

`expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`; krikri output is never used as the recording.