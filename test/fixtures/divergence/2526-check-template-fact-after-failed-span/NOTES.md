# #2526 - a check-mode template's fact read past a failing span still warns

- Issue: https://github.com/weirdbricks/krikri/issues/2526
- Role: `aalaesar.backup_nextcloud` (ubuntu), round round29949071
- Class: check-mode output - krikri dropped the whole
  `[DEPRECATION WARNING]` / `[WARNING]` tail ansible printed

**What diverged.** In check mode both engines failed the role's "set archive
name" task (`_nc_status.stdout` is `''` after the skipped `command:`, so
`|from_json` raises). Real ansible still printed, after the recap:

- the `[DEPRECATION WARNING]: INJECT_FACTS_AS_VARS ...` block Origin'd at the
  role's `vars/main.yml` `nc_archive_name` line, and
- the `[WARNING]: Unable to use '/var/www/.ansible/tmp' ...` module warning a
  `command:` that ran under `become_user: www-data` emitted (the become
  user's own `remote_tmp` under an unwritable `/var/www`, from a process cwd
  the become user cannot read).

krikri printed neither.

**Why krikri had it wrong.**

1. ansible-core 2.19's marker defers each output node's error to the
   template's finalization, so EVERY `{{ }}` expression of a template is
   evaluated - `{{ ansible_date_time... }}` is read even though the earlier
   `{{ nc_status.versionstring }}` raised. krikri's span-by-span substitutor
   raised at the first failing span; the reads the template would have made
   were only replayed on the paths `substitute` itself ran, and the
   strict-undefined probe re-rendering a variable's stored value calls
   `substitute_impl` directly - so `nc_archive_name`'s own render, the one
   naming the fact, never replayed them.
2. The skipped result really does carry the module's `warnings` (the verbose
   dump shows it), but the skip display branches print the `skipping:` line
   and never emitted them; real's Display prints module warnings whenever the
   module ran, skip or not.

**Fix.** `VarSubstitutor#render_replaying_frame_reads` is now the ONE wrapper
every template render goes through (`substitute`, the strict-undefined probe
in `raise_if_nested_value_undefined`, the brace re-pass), so a failed render
always replays its root-frame fact reads through the already-shared
`VarSubstitutor.emit_aborted_template_fact_reads` ->
`ResultDisplay.emit_top_level_fact_deprecation` chain. `ResultDisplay.
emit_result_warnings` is the ONE emitter of a result's `warnings` list,
called by the executed-result display and by both skip-display branches
(`finish_single_task`, `finish_looped_task`).

**Fixture.** The failing task verbatim; the role's `vars/main.yml` is the
case's vars file and the skipped `command:` that registers `_nc_status` is
the role's "get nextcloud status". The play is pointed at localhost (the
`/var/www` half is host-specific and not asserted here). `expected.out` came
from `bin/krikri-capture-case` against real ansible-core 2.21.6 in `--check`.
