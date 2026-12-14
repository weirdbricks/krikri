# #2722 - inventory source diagnostics: warning text and -vvv plugin name

- Issue: https://github.com/weirdbricks/krikri/issues/2722
- Class: output diagnostics (inventory warnings, `-vvv` source lines)

**What diverged.** Two diagnostics around inventory sources differed:

- An unparseable source is reported as exactly
  `[WARNING]: Unable to parse <path> as an inventory source`. krikri
  appended its own exception (`: Inventory file not found: ...`).
- At `-vvv` real names the plugin that actually parsed each source
  (`Parsed /path/d.sh inventory source with script plugin`, one line per
  file inside a directory). krikri guessed from the path/extension, so an
  executable script and a directory were both reported as `ini`.

**Root cause.** The warning printed `failure.message` after the source
line, and the `-vvv` block re-derived a plugin name from
`File.extname`/`File.exists?` instead of what the parser did.

**Fix.** The source-level warning no longer carries the exception (real
prints the failure as its own per-plugin block, see #2721); the parser now
records the real dispatch result - `declined parsing` per rejected plugin
and `Parsed ... with ... plugin` for the one that took the source - and
`-vvv` prints those lines verbatim after the config-file line.

**This case.** `flags.txt` runs the issue's `-vvv` invocation with the
harness's implicit `-i localhost,`, the issue's dynamic `d.sh`, a missing
`nope.ini` and an `invdir/` directory holding one INI file: the transcript
pins `Parsed ... with host_list plugin` / `Parsed ... with script plugin`
(never `ini`), the per-FILE `Parsed .../invdir/a.ini ... with ini plugin`
line a directory source produces (never a line for the directory itself),
every `declined parsing` line real prints, and the exception-free
`Unable to parse ... nope.ini` warning. `d.sh` declares `_meta.hostvars` so the transcript does not also
carry real's deprecation warning about collecting host vars with `--host`,
which is an unrelated gap in krikri's script-plugin diagnostics, not this issue. Captured from real ansible-core
2.21.6 with `bin/krikri-capture-case`; `env.txt` silences this capture
machine's own cryptography deprecation warning, which krikri cannot emit
(see the corpus README).
