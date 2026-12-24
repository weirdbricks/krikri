# #3403 - mount argument-validation messages/order, `name:` alias precedence, mkdir-dir failure, check-mode ephemeral msg

- Issue: https://github.com/weirdbricks/krikri/issues/3403
- Module: `ansible.posix.mount` (ansible.posix 2.1.0 shadow tree in `envcoll/`, ansible-core 2.21.6)

## What diverged

Found by the code-quality audit of `plugins/mount.cr` (#3403), against real
ansible-core 2.21.6:

1. Validation messages and order: missing path/state combined into
   "missing required argument: path and state are both required" (real:
   "missing required arguments: path" / "...: state"); bogus state read
   "state must be one of ..." (real: "value of state must be one of: ...,
   got: bogus"); present without src/fstype always named both (real names
   only the missing ones); and the unsupported-parameter check ran first
   (real AnsibleModule order is required -> choices -> required_if ->
   unsupported, so a task missing src/fstype *and* carrying a bogus key
   reports the required_if failure).
2. With both `path:` and `name:` given, krikri used `path:`; real
   AnsibleModule applies the alias over the canonical name, so the fstab
   entry lands under `name:` (fixed; the both-set case's console warning
   is a separate engine gap, filed from #3403, so the case exercises the
   alias alone).
3. `state: ephemeral` with an un-creatable mountpoint (path beneath a
   regular file): krikri discarded the mkdir failure and then failed with
   mount(8)'s text; real fails "Error making dir <path>: [Errno 20] Not a
   directory: '<path>'" before mounting. The same applied to
   `state: mounted`.
4. Check-mode ephemeral on an unmounted path reported
   `msg: "Would mount (check mode)"`; real reports no msg (the
   registered result carries an empty/absent msg like every exit_json).

`env.txt` sets `ANSIBLE_DEPRECATION_WARNINGS=0` (same rationale as the
3112 case: warning-tier output differs per capture environment; this
case pins validation/fstab/mkdir text, not warnings). fstab is written
inside the case scratch dir and the mkdir case needs no privileges, so
the case replays in-process.

`expected.out` is `bin/krikri-capture-case`'s capture from real
ansible-core 2.21.6.
