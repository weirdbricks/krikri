# #2647 - replace on a symlink rewrites the link's target

- Issue: https://github.com/weirdbricks/krikri/issues/2647
- Module: `ansible.builtin.replace`
- Class: host-state gap (identical stdout, different file system)

## What diverged

`replace.py` takes its backup on the path the task named, then does
`path = os.path.realpath(path)` before `write_changes`, so the atomic move
lands on the file the link points at and the link survives. This engine
renamed its staging file onto the given path, so `link.txt` became a regular
file and `target.txt` kept its old content:

```
 real:   islnk=True  isreg=False , target.txt = ["alpha", "BETA"]
 krikri: islnk=False isreg=True  , target.txt = ["alpha", "beta"]
```

Both engines print `changed: [localhost]` and `1 replacements made`, so only
reading the two files back (and stat'ing the link with `follow: false`) shows
it. Found by this issue's replace parity review against ansible-core 2.21.6;
the fix resolves the destination the way replace.py does (`File.realpath`)
for the write, its staging temp and its ownership preservation, while the
diff headers and the backup name keep using the path the task named.

## Fixture

`target.txt` is not committed - the case's own `check_mode: false` copy seeds
it with an explicit `mode: '0644'`, and the `file: state: link` task creates
the symlink, so neither depends on the recording host's umask.

`expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`.
