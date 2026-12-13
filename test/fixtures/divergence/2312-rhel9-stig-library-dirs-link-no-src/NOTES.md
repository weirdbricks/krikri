# #2312 - a `file:` task with no `src:` over an existing symlink must not fail

- Issue: https://github.com/weirdbricks/krikri/issues/2312
- Role: `ansible-lockdown.rhel9_stig` (rocky host, round `logs___1796375226`,
  round29939660)
- Class: behavioural - a task ran on one side only (krikri aborted the play)

**What diverged.** `tasks/Cat2/RHEL-09-232xxx.yml`'s
"MEDIUM | RHEL-09-232210 | PATCH | RHEL 9 library directories must be owned by
root." is a `ansible.builtin.file` loop over `/lib`, `/lib64`, `/usr/lib` and
`/usr/lib64` with only `path:` and `owner: root` - no `state:`, no `src:`. The
role host is a merged-`/usr` Rocky 9, so `/lib` and `/lib64` are symlinks into
`/usr` while `/usr/lib` and `/usr/lib64` are real directories:

```
- ok: [testhost] => (item=/lib)
- ok: [testhost] => (item=/lib64)
- ok: [testhost] => (item=/usr/lib)
- ok: [testhost] => (item=/usr/lib64)
```

krikri printed `failed,failed,ok,ok` instead - `src parameter required for
state=link` - and, because the loop is fatal, ended the play there: 317 blocks
against real's 537, with its transcript going straight from that task to
`PLAY RECAP` where real went on to `RHEL-09-232215`.

**Why real is `ok`.** `file.py` defaults an absent `state:` to the dest's
current state, so a symlink dest resolves to `state=link`, and its
`ensure_symlink` reads `src` off the link itself - *"If src is None that means
we are expecting to update an existing link"* - instead of requiring the
parameter. `src` is only mandatory when a link has to be CREATED:

```
if prev_state in ('hard', 'file', 'directory', 'absent'):
    if src is None:
        module.fail_json(msg='src is required for creating new symlinks')
```

So the task is a pure attribute update on all four items (`owner: root` is
already what they are, hence `ok`, not `changed`).

**Fixture.** The task is copied verbatim from the role, with the role's own
`defaults/main/main.yml` gate (`rhel_09_232210: true`) supplied as a play var
so the `when:` still resolves. Nothing is mutated: `owner: root` matches what
`/lib`, `/lib64`, `/usr/lib` and `/usr/lib64` already are, which is why the
captured transcript needs no privilege escalation (and why the round's
`changed=44` came from elsewhere).

**Fix.** `handle_link` now takes the no-`src:` branch over an existing symlink:
the link's own target becomes the implied `src` when `follow:` is on (real's
default), which then reports the already-correct link as `ok`; with
`follow: false` real never reads the target and echoes `"src": null`, which
`implied_link_src` reproduces.
