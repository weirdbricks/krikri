# #2126 - kpg: `user:` with a fractional `expires:` leaves a different /etc/shadow

- Issue: https://github.com/weirdbricks/krikri/issues/2126
- Playbook: `000000-multi-user-happy` (krikri-playbook-generator), task
  `User #0.0`
- Class: state, happy path - the engines' transcripts, exit codes and
  PLAY RECAPs are identical; the hosts diverge by one byte of `/etc/shadow`
  (583 bytes after real ansible, 582 after krikri).

**What diverged.** The task creates account `kpgukxu55` with
`expires: 97.90182453979152`. Real ansible runs
`useradd ... -e 1970-01-01 kpgukxu55`, so the new account's shadow expire
field (field 8) is `0`. krikri ran `useradd` without `-e` at all and left
that field empty - the only byte of difference.

**Why.** `expires:` is a native YAML float here, so krikri's parser hands
the plugin the demoted text (`"97.90182453979152"`) plus the native value
under `NON_STRING_PARAM_PREFIX`. The plugin read only the text with
`to_i64?`, which returns nil for anything but digit-only text, so the whole
`expires:` branch (create `-e`, modify `-e`, `local:`'s `lchage -E`) was
skipped. ansible-core's module has `type='int'` on the param, so
`check_type_int` converts the float to 97 (`int()` truncates toward zero)
before user.py ever builds its `time.gmtime(97)` / `useradd -e` argument.

**Fixture.** `task.yml` is the issue's `User #0.0` task verbatim. Creating
the account mutates /etc/passwd, /etc/shadow, /etc/group, /etc/subuid,
/etc/subgid and /etc/gshadow, which needs root on a real host, so this case
is live-only (`live/cases.txt`) and ships no `playbook.yml`/`expected.out`:
the transcripts match, and a transcript replay could never see the state
difference. The exact command shapes the fix restores (create `-e`, modify
`-e`, same-day no-op) are pinned in-process by
`test/integration/user_param_coverage_test.cr`'s `expires` examples, and the
int-conversion helper by `test/unit/user_state_test.cr`.
