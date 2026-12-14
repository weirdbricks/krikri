# #2747 - the csvfile lookup: TAB default, documented options, every term

- Issue: https://github.com/weirdbricks/krikri/issues/2747

**What diverged.** ansible.builtin.csvfile (`plugins/lookup/csvfile.py`)
defaults `delimiter` to `TAB` (its docs call the name misleading), honours
`file`, `col` (0-based), `keycol` (0-based), `default` and `encoding`, and
runs once per term, concatenating each term's hit. krikri hard-coded a comma
delimiter, ignored `keycol`/`default`/`encoding`, only ever read the first
term, and answered the literal `undefined` where the plugin answers an empty
sequence. A hit whose `col`/`keycol` is past the row's end is an uncaught
`list index out of range`, which the plugin reports as its own failure.

**Fixture.** `d.csv` is the issue's comma file: with no `delimiter=`, the
TAB scan matches no row, so the lookup renders `[]`; `delimiter=,` returns
`red`; `default=none` answers `none`; `query()` keeps the list; `wantlist`
keeps `['red']`; two terms concatenate; `keycol=1 col=0` searches the second
column and returns the first. `q.csv` pins the csv module's quoted-field
handling and `t.tsv` the `TAB`/tab delimiter spellings.

**Capture note.** On the capturing box `/usr/local/bin/ansible-playbook`
(python 3.13) prints a `CryptographyDeprecationWarning` from
`ansible/_internal/_ssh/_ssh_agent.py` on every start; every committed case
omits it, so the capture ran with `PYTHONWARNINGS=ignore`. Everything else is
real ansible-core 2.21.6's own transcript.

**Note on the issue's repro.** csvfile's `col` is 0-based in 2.21.6
(`read_csv` returns `row[col]` with `col` default 1), so the issue's
`delimiter=, col=2` on a two-column file is an `IndexError` in real, not
`"red"`. This fixture pins the verified 0-based behaviour instead.
