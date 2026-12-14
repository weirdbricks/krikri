# #2798 - the with_sequence loop source counts down instead of failing

- Issue: https://github.com/weirdbricks/krikri/issues/2798

**What diverged.** `with_sequence:` is a `query()` over the `sequence` lookup
plugin, so an impossible range must fail the task with the plugin's own
`sanity_check` refusal. #2756 fixed that for the lookup itself
(`The lookup plugin 'sequence' failed: to count backwards make stride
negative`), but the loop source used its own `LoopResolver` implementation,
which silently invented `stride=-1` for a descending range and iterated
`1, 0` where real stops the play. The same resolver also lacked the plugin's
`[start-]end[/stride][:format]` shortcut form and its other sanity rules
(count/end exclusivity, a negative stride on a forward range, a bad format
string).

**Fix.** `LoopResolver.with_sequence` now parses and validates through the
shared `LookupPlugins.sequence_options`/`sequence_sanity_error`/
`sequence_total` helpers the lookup uses, and the parser defers an impossible
literal spec to execution time so the failure carries the loop-lookup shape
real prints for a `query()` failure: the `[ERROR]` line plus
`Origin: <unknown>` and `invoke_lookup()`, then a bare-msg fatal.

**Fixture.** Control tasks for the shortcut form (`2-10/2`) and a valid
descending range (`start=3 end=1 stride=-1`), then the shortcut backwards
range (`3-1`), `count=` together with `end=`, and the issue's own
`start=1 end=0` repro. `expected.out` is real ansible-core 2.21.6, captured
with `PYTHONWARNINGS=ignore` (this box's ansible import chain prints an
unrelated CryptographyDeprecationWarning on stderr, pinned in `env.txt` the
same way 2738/2749 do).
