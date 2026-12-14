# #2818 - constructed strict failure: per-plugin warning blocks

- Issue: https://github.com/weirdbricks/krikri/issues/2818
- Class: inventory source diagnostics (`constructed` plugin failure reporting)

**What diverged.** A `constructed` source whose `strict: true` expression
failed was reported as the bare
`[WARNING]: Unable to parse <path> as an inventory source` line (or, for a
source inside an inventory directory, dropped the whole `-i` directory).
Real reports it like any other rejected source: one warning per plugin the
manager tried, naming the plugin and the expression error, plus the
two-level `<<< caused by >>>` chain the constructed plugin raises
(`Failed to parse '<path>'.` wrapping the real expression error).

krikri also applied a standalone constructed source to an empty inventory
instead of the hosts merged so far, so a standalone `-i` constructed file
could silently do nothing (or fail with the wrong message).

**Root cause.** The parser dispatched a constructed source through the
plugin machinery against a fresh empty inventory, where a strict expression
has no hosts to fail on. A directory source then applied the options to the
merged inventory outside that dispatch, so the subsequent failure had no
plugin attempt attached to it and the CLI fell back to the per-source
warning (the exception also escaped the directory parse entirely). A
standalone source never applied its options to the merged hosts at all.

**Fix.** A constructed source's options are applied, inside the plugin
dispatch, to the inventory real's manager has accumulated so far (the
source's `partial_target`), so a strict failure becomes an `auto` (or
`constructed`) attempt failure. Constructed failures now carry real's
cause chain (`Failed to parse '<path>'.` -> expression error), and the
warning renderer prints every level of it, with `Origin:` only on the
wrapper. The directory parser no longer has a separate constructed
branch: the normal dispatch applies the options at the source's sorted
filename position, and a per-file failure no longer drops the directory.

**This case.** `inventory.ini/` is a directory inventory holding the host
file plus three failing constructed sources (compose, groups, keyed_groups);
`flags.txt` adds the same three failures as standalone `-i` files, so both
paths and all three expression kinds are pinned in one run. `-vvv` is in
`flags.txt` so the transcript also pins real's `Parsed ...`/`Using
inventory plugin ...`/`declined parsing` source lines for every file. The
warning blocks are identical at the default verbosity, which only drops
those `-vvv` stdout notices. Captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`; `env.txt` silences this capture machine's own
cryptography deprecation warning, which krikri cannot emit (see the corpus
README).
