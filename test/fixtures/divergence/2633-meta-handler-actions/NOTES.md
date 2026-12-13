# #2633 - a `meta:` action used as a handler is never a module run

- Issue: https://github.com/weirdbricks/krikri/issues/2633
- Module: `ansible.builtin.meta` (as a handler)
- Class: krikri crashed with an unhandled exception

**What diverged.** Real's strategy dispatches a `meta:` task the same way
whether it came from a play's task list or from a handler's: the
`RUNNING HANDLER [name]` banner (the meta branch's task-start callback),
no result line, no recap bucket. krikri's handler path had no meta branch
at all - it read the handler's "module" name (`_meta`) and tried to upload
it, dying with `Unhandled exception: Plugin binary not found: _meta`
plus a Crystal backtrace, for EVERY meta action used as a handler.

**Fixture.** The issue body has no repro (the stats rows that opened it
are the `include_vars` typo of #1232/#1234, misattributed to the playbook's
lead module - see the issue's closing comment). This playbook is the
handler shape the review's live sweep against ansible-core 2.21.6 found:
a notified handler whose action is `meta: clear_facts`, with a task after
the flush to pin that execution continues and that the handler adds
nothing to the recap (`ok=2 changed=1`, no `ok` for the meta handler).
`inventory.ini` pins the interpreter so real's discovery warning never
enters the recording.
