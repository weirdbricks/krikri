# #3265 - authorized_key with an empty key and exclusive=true must clear the file

- Issue: https://github.com/weirdbricks/krikri/issues/3265
- Role: cybergrind.fan (`setup default authorized keys`)
- Class: behavioural bug (`changed` vs `ok`, existing keys left in place)

**What diverged.** `ansible.posix.authorized_key` has no early return for an
empty key: it still runs `enforce_state` with an empty `new_keys` list, so
`exclusive: true` deletes every existing key, writes the now-empty file and
reports `changed`. krikri returned "No key provided, nothing to do" before
reaching that logic, reporting `ok` and leaving the old keys in place.

**Fixture.** A localhost play seeds an `authorized_keys` file and then runs
the role's `authorized_key` task shape (`key: ""`, `exclusive: true`) with
`path:` pointed at `{{ playbook_dir }}/authorized_keys` so the path normalizes
to `<WORK>` and `manage_dir: "false"` keeps the change to that one file.

`expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`, from this directory.
