# community.general.npm: `latest`, `None@version` and absent-with-version

- issue: #2606
- class: module behaviour (state handling and parameter plumbing)
- parity target: ansible-core 2.21.6 + community.general 13.5.1
- captured with: `bin/krikri-capture-case test/fixtures/divergence/2606-npm-state-semantics`

Four divergences, one per task in `playbook.yml`:

- `state: latest` was treated as `state: present`. Real `main()` runs
  `npm outdated` (even in check mode) after the `npm list` probe, then runs
  `npm update` when it reported anything - so an installed-but-outdated
  package is `changed` and registers `changed: true`; krikri reported `ok`
  and never ran either command.
- `version:` without `name:` built `name_version` with 11.2.1's string
  concatenation and crashed the module. The pinned collection uses an
  f-string, so the install target is the literal `None@<version>`.
- `version:` was appended to the uninstall target (`npm uninstall foo@9.9.9`).
  `Npm.__init__` ignores the version for `state: absent`; real uninstalls the
  bare name.
- a `npm list` payload that is not JSON makes `json.loads` raise inside
  `list()`, and that JSONDecodeError is turned into
  `Failed to parse NPM output with error <CPython message>`. krikri treated
  the output as "no dependencies" and went on to install.

`pathbin/npm-*` are stand-ins that log their argv (including the package
spec) to `commands.log`; the final tasks print that log, so the exact
command sequence is part of the transcript. The malformed-list stub prints
`not json` and exits 0, which is the only way to reach the parse-failure
path deterministically.

`expected.out` is real ansible-playbook 2.21.6's transcript over this
directory, captured with the corpus tool (HOME in scratch, collections from
the user site-packages, so community.general 13.5.1 - the same npm.py as the
generator's 12.5.0 pin for this module).
