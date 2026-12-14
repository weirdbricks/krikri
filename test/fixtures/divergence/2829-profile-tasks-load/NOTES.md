# #2829 - profile_tasks is emulated where real cannot load the callback at all

- Issue: https://github.com/weirdbricks/krikri/issues/2829
- Found by the 2026-12-14 KNOWN_MISSING audit
- Diverged on krikri 0.9.3828 vs ansible-core 2.21.6

**What diverged.** `ansible.posix.profile_tasks` lives in the ansible.posix
collection, not in ansible-core. On a controller without that collection real
cannot load the callback: it prints `[WARNING]: Skipping callback plugin
'ansible.posix.profile_tasks', unable to load` on stderr once at startup and
produces no timing blocks. krikri matched the name in
`ANSIBLE_CALLBACKS_ENABLED` and printed its emulated timing display anyway -
a timestamp line under every banner and a TASKS RECAP block - while the skip
warning real prints was missing entirely.

**Confirmed against real (2.21.6).** With ansible.posix absent:

- All four spellings - `profile_tasks`, `ansible.posix.profile_tasks`,
  `ansible.builtin.profile_tasks` and `ansible.legacy.profile_tasks` - resolve
  to the same plugin (the bare name and the two prefixed forms through
  ansible_builtin_runtime.yml's redirect) and print the same skip warning,
  under the name exactly as configured.
- One warning per entry, in `ANSIBLE_CALLBACKS_ENABLED` order, on stderr
  after the inventory warnings and before the first PLAY banner.
- Any other unloadable name (`other_callback`) takes the same path.
- With a collection tree supplying `plugins/callback/profile_tasks.py` all
  four spellings load it (verified with a stub plugin, which real executes);
  a local `callback_plugins/profile_tasks.py` only wins for the two legacy
  spellings.

**Root cause.** krikri-playbook.cr matched the two names it could emulate
without ever asking the callback loader whether a loader path carries the
plugin, so it treated a name real refuses as an emulation request.

**Fix.** `ANSIBLE_CALLBACKS_ENABLED` entries are now resolved just before the
first PLAY banner (where real's TaskQueueManager loads them): an emulable
spelling turns the display on only when `CallbackPluginLoader` finds its
plugin (the collection for the FQCN and `ansible.builtin.`, the legacy paths
then the redirect for the two legacy spellings); otherwise it falls through
to real's own skip warning.

**This case.** The issue's env with every spelling plus one unrelated absent
callback, and `ANSIBLE_COLLECTIONS_PATH` replaced by a nonexistent directory
so "ansible.posix is not installed" holds on any capture or replay host. Two
`debug` tasks, so a wrongly enabled display would add both a timestamp line
and the TASKS RECAP block; `expected.out` pins the order of all five skip
warnings and the absence of both.
