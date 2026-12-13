# #2649 - pamd: the insert actions drop the comment/blank lines they walk over

- Issue: https://github.com/weirdbricks/krikri/issues/2649
- Role: none single - a coverage review of `community.general.pamd`
  (3.8% divergent share over the last 5 weeks) against
  community.general 12.5.0's `pamd.py` and ansible-core 2.21.6.
- Class: behavioural gap (the bytes of the service file pamd writes) plus
  an output gap (the failure wording for an unreadable service file).

**The recorded row was misattributed.** The stats rows that filed this
(`kpg___1794833367`, `000024`/`000030-multi-pamd-chaos.yml`, signature
`98eff45eb226`) share that signature with the round's nsupdate rows, and
`SHA256("ansible:[ERROR]: Task failed: Module failed: Failed to create
DNS record (rc: N)")[0,12]` is exactly `98eff45eb226`: the first changed
line of those multi-task playbooks was nsupdate's own DNS-servfail
failure, not a pamd line. `triage_group` files the signature as
`kpg:nsupdate` (issue #1378), which landed as 0.9.2802 on 2026-11-16,
hours after the round ran. A fresh `--count 12 --chaos-percentage 40`
pamd batch on current main is 26/26 comparisons identical.

The corpus cannot exercise the module body either: the generator draws
`name` from its generic nonsense-string pool, so every generated pamd task
dies on `Unable to open/read PAM module file /etc/pam.d/<random>`, and the
mutated `type`/`state` shapes die in argspec validation. This case is
hand-written for that reason, with the service files created by the play
itself under `{{ playbook_dir }}`.

**What diverged.** `PamdService.insert_before`/`insert_after` walk over the
`PamdComment`/`PamdEmptyLine` neighbours of the matched rule and then
relink the doubly linked list (`previous_rule.next = new_rule`,
`current_rule.next = new_rule`), which replaces the link that led to those
lines - real DROPS them from the file it writes. Krikri spliced the new
rule into its array and kept them. Only `insert_before`'s head case
(`current_rule.prev.next = new_rule`) keeps leading comments, which krikri
already got right. Verified live: `state: after` on a rule followed by a
comment or blank line, and `state: before` whose preceding rule is
separated from the match by a comment or blank line, both lose those lines
on real ansible and kept them on krikri.

Also pinned here: a `name` that resolves to the directory itself. Real's
`except OSError` prints Python's `OSError` str for whichever errno the open
raised (`[Errno 21] Is a directory: '<path>'`), where krikri only knew
ENOENT and crashed the plugin on anything else (`Plugin execution failed:
read (<path>): Is a directory`).

**Fix.** `plugins/pamd.cr` deletes the walked-over comment/blank lines
before inserting (both branches of `insert_after`, and `insert_before` when
a real line precedes), and reads the service file through a rescue that
reports the open's own errno and strerror, with EISDIR mapped for the
directory case Crystal surfaces as a bare `IO::Error`. The backup name also
became pid-shaped (`<path>.<PID>.<stamp>~`, `PluginInvocation.serial`)
instead of the file owner's uid - that value is per-run nondeterministic on
both engines and masked by the round harness, so it cannot be pinned here;
see `test/integration/pamd_validation_test.cr` for its shape check.

**Fixture.** Hand-written (the generated playbooks never reach the module
body, see above). `expected.out` was captured with `bin/krikri-capture-case`
from ansible-core 2.21.6. The `# Updated by Ansible - <stamp>` line pamd
writes is blanked to a fixed token inside the play, because it is the run's
own clock.

**Remaining gaps found by the review, not fixed here** (both are
malformed-input paths where real os-level crashes, and the second's text is
CPython-version-specific):

- A bracketed control whose entries contain an empty item (e.g.
  `[success=1  default=ignore]`, two spaces) makes real keep the empty entry
  in `PamdRule._control` and crash in `validate()` on `value, action =
  control.split("=")`: `Module failed: not enough values to unpack (expected
  2, got 1)`, file untouched. Krikri collapses empty entries, validates
  clean and rewrites the file.
- `state: absent` removing the ONLY line of a service file makes real crash
  relinking the list (`current_line.next.prev = None` on a None next):
  `Module failed: 'NoneType' object has no attribute 'prev' and no __dict__
  for setting new attributes` (the second clause is CPython 3.13's own
  wording). Krikri removes the line and writes the file.
