# yum_repository: configparser's file bytes, diff payload and fs attributes

- issue: #2580
- role context: kpg-playbook discovery, `yum_repository` divergent in 8 of 228
  rows over the last five weeks (3.5%)
- parity target: ansible-core 2.21.6
- task: `ansible.builtin.yum_repository`, all reposdirs redirected under the
  case's own scratch tree (nothing under /etc is touched)

## What diverged

The plugin used to treat the `.repo` file as raw text: it spliced a rendered
`[name]` block into the existing bytes, compared raw-bytes-before with
raw-bytes-after for `changed`, and printed that same raw text as the diff. Real
`yum_repository` runs the WHOLE file through Python's `configparser` and then
uses two different views of it, which this case pins:

- **`changed` and the diff payload** come from `YumRepo.dump()`: sections and
  keys sorted, one blank line after each section, and a multi-line value
  rendered with a BARE newline. A hand-edited file whose values already match
  is therefore an unchanged ok, left exactly as written (comments and spacing
  included). krikri reported changed and rewrote it.
- **The file on disk** comes from `configparser.write()`: comments and blank
  lines dropped, keys lowercased and `key = value` normalized, multi-line
  values written as tab-indented continuation lines, sections in insertion
  order with the touched section REMOVED and RE-APPENDED (so it moves to the
  end of a shared file). For a multi-value `baseurl` the diff showed `a` / `b`
  on unindented lines while the file carried the tab - krikri printed the tab
  in the diff and doubled it in the file.
- **`state: absent`** removes only its section and rewrites the rest; the file
  is deleted only once no sections remain. krikri deleted the whole file,
  dropping the other sections.
- **Explicit nulls** are skipped by `add()` (`if value is None: continue`), so
  `gpgcheck: ~` writes nothing rather than `gpgcheck = 0`; `file: ~` falls
  back to `name:` (`if (file := ...) is None`).
- **`mode:`/`owner:`/`group:`** are applied by
  `set_fs_attributes_if_different` whenever the dest is a file - including
  when the content was already correct (a mode-only drift is `changed: true`)
  - and under `--check` a drift is still REPORTED without being applied. A
  symbolic mode (`u+x`) is resolved against the current mode, so it too only
  reports changed when the resulting bits differ - krikri applied it without
  reporting anything.
- A fresh file gets `0666 & ~umask` (`open(dest, 'w')`), not a hard-coded
  0644 - this case runs under `umask.txt` 002, so real creates 0664.

## Corpus fit

`playbook.yml` creates a repo with multi-value `baseurl`/`gpgkey` under
`--diff` (the diff payload) and then `cat`s the file (its bytes), reruns it
(idempotence), and repeats the exercise for a hand-edited file, a two-section
file (update + absent, section order and survival), `file: ~`, explicit-null
options, a mode-only / check-mode / symbolic mode drift. `hand/hand.repo` and
`multi/multi.repo` are the case's seeded input files.

`expected.out` is a fresh capture from ansible-core 2.21.6 over this directory
(`<WORK>` stands in for the case's scratch directory):

    bin/krikri-capture-case test/fixtures/divergence/2580-yum-repository-file-bytes

Scope notes (not pinned here because they need input no role writes): a repo
file that is not valid UTF-8 makes real crash in configparser's decode, a
symbolic mode with several operations in one clause is resolved by the shared
`resolve_symbolic_mode` in the same way copy does, and `attributes:`/SELinux
options remain unimplemented (see the plugin's own comment).
