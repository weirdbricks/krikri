# community.general.npm: `state: latest` in check mode

- issue: #2606
- class: check-mode behaviour
- parity target: ansible-core 2.21.6 + community.general 13.5.1
- captured with: `bin/krikri-capture-case test/fixtures/divergence/2606-npm-latest-check-mode`

`main()`'s `latest` branch calls `list()` and then `list_outdated()` before
it decides anything, and `list_outdated()` runs even in check mode
(`_exec(["outdated"], True, False)`). A package that is installed but behind
therefore makes the task `changed` in `--check` without either mutating
command starting. krikri treated `latest` as `present`, skipped the outdated
probe and reported `ok`.

The stub `pathbin/npm` prints a `dependencies` entry for `list` and an
outdated row for `outdated`; `flags.txt` runs the playbook under `--check`.
`expected.out` is real ansible-playbook 2.21.6's transcript over this
directory, captured with the corpus tool (community.general 13.5.1, the same
npm.py as the generator's 12.5.0 pin for this module).
