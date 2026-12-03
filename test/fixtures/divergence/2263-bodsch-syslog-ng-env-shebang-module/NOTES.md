# bodsch.syslog_ng: a library module with an `#!/usr/bin/env python3` line

- issue: #2263
- role: bodsch.syslog_ng (ubuntu, 1.6.0)
- round: round29938129 (krikri 0.9.3414, commit 28daaf04209d)
- phases: cold, warm and check alike
- task: `detect config version` (`tasks/configure.yml:3`)
- divergence: real ansible FAILED the task, krikri reported `ok` and ran on
  to the next seven tasks:

  ```
  -[ERROR]: Task failed: Action failed: The module interpreter '/usr/bin/env python3' was not found.
  +ok: [testhost]
  ```

  The task runs the role's own `library/syslog_cmd.py`, whose first line is
  `#!/usr/bin/env python3`. Real launches a module through that line:
  `module_common._extract_interpreter` splits it into the interpreter
  `/usr/bin/env` plus the argument `python3`, and `_get_shebang` only
  REWRITES an interpreter whose basename is `python` - an `env` line (or any
  other non-`python` name) keeps its own text. `ShellBase.build_module_command`
  then joins that text and the payload path with `shlex.join`, so the command
  it sends is

  ```
  /bin/sh -c ''"'"'/usr/bin/env python3'"'"' /home/.../AnsiballZ_syslog_cmd.py'
  ```

  - one quoted word, which the target's `sh` can exec neither as a path nor
  as a command. `sh` answers `/bin/sh: 1: /usr/bin/env python3: not found`
  even on a host where `python3` resolves (live-verified vs 2.21.6 on this
  box), and the non-JSON output makes real's action layer raise its
  module-interpreter-not-found error.
- krikri's side: `PythonModuleRunner` uploads the module source and runs it
  through the target python it resolved itself, so the shebang line never
  mattered and the module ran (version 4.8 came back to the role's `set_fact`
  and `assert`). Fixed by resolving a module source's own interpreter line
  the way `_get_shebang` does and probing THAT launch text in the
  module-interpreter-not-found check.
- note this is not the host: the same failure reproduces on a box with
  `/usr/bin/python3` installed, because a line carrying arguments is quoted
  into one word unconditionally.

## Corpus fit

`expected.out` is a fresh capture of `playbook.yml` from real ansible-core
2.21.6 over this directory. `<WORK>` stands in for the case's scratch
directory.

Adaptations, all of them about running the role's failing task alone:

- `roles/bodsch.syslog_ng/` is the role trimmed to its `library/syslog_cmd.py`
  (the file verbatim) and a `tasks/main.yml` holding only the
  `detect config version` task, also verbatim. The module body never runs -
  both engines stop at its interpreter line - so the round's installed
  syslog-ng is not needed, and neither are the role's prepare/install steps
  (they install packages) or its defaults.
- the play keeps `gather_facts: false` and drops the role play's
  `become: true`: a privilege-escalation path is irrelevant to the
  interpreter resolution and cannot run in-process.
- `inventory.ini` pins the interpreter on the `[local]` host, the only
  spelling both engines read alike, to keep real's interpreter-discovery
  warning out of the transcript.

Capture it with:

    bin/krikri-capture-case test/fixtures/divergence/2263-bodsch-syslog-ng-env-shebang-module
