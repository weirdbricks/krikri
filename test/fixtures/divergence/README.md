# Divergence regression corpus

One directory per divergence, replayed by
`test/integration/divergence_corpus_test.cr`. A case pins the **real**
`ansible-playbook` transcript for the role YAML that actually hit the bug, so
the replay compares the whole transcript and fails on EXTRA output exactly as
it fails on missing output. Hand-written `must_include` assertions could only
ever catch the missing half, and the invented YAML often pinned a different
trigger than the role hit - which is why closed divergences kept coming back
("Previously closed as #N").

## Case layout

```
<issue-number>-<slug>/
  playbook.yml     entry playbook; the failing task YAML is the real role's,
                   copied verbatim and only adapted to run against localhost
  roles/           the role (or the trimmed part of it) the YAML came from
  inventory.ini    optional; pins the interpreter on the [local] host (a
                   multi-host issue inventory pins it on every host that runs
                   modules, e.g. 1687/1704)
  flags.txt        optional, one CLI flag per line (e.g. --check)
  env.txt          optional, one NAME=value per line; overrides the harness
                   environment for a case that depends on the RUNNING
                   process's own variables (e.g. a PATH with no rsync)
  umask.txt        optional, one octal umask (e.g. 002); runs the engine child
                   under it, for a case whose file-mode state depends on the
                   process umask (archive's new dest, issue #2545)
  always-fail      optional stub transport: an inventory points a dead ssh
                   host's ansible_ssh_executable at it (1681/1687/1688/1704)
  expected.out     real ansible-playbook's transcript, `<WORK>`-normalized
  NOTES.md         issue URL, role, what diverged and why
```

`playbook.yml` + `roles/` are the case's *input*, and so is a helper script
like `always-fail` (a case may not need a live service to reproduce a
transport failure). Everything else must be regenerated from real ansible,
never from krikri's own output. A helper is addressed from the inventory
with a case-relative path (`./always-fail`): the replay and the capture
tool both run the playbook from inside the case's scratch directory.

## Capturing `expected.out`

```bash
bin/krikri-capture-case test/fixtures/divergence/<case>
```

The tool (`./build.sh` builds it; the source is `krikri-capture-case.cr`) copies
the case into a scratch directory, runs the pinned real
`ansible-playbook` there with `HOME` pointed at the scratch tree, and writes
the normalized transcript to `expected.out`. Capture rules:

- ansible-core **2.21.6** is the parity target. This box has it in the
  invoking user's site-packages while `/usr/bin` carries an older 2.19.11, and
  the cases run with `HOME` pointed at their scratch tree - which hides that
  user site-packages. The script therefore pins the 2.21.6 tree on
  `PYTHONPATH` and refuses to capture from anything that does not report
  `core 2.21.6`. Never capture from `krikri-playbook`: that would enshrine the
  bug.
- `env -u ANSIBLE_GATHERING -u ANSIBLE_CACHE_PLUGIN
  -u ANSIBLE_CACHE_PLUGIN_CONNECTION` and `ANSIBLE_NOCOLOR=1`, always - this
  box's `ANSIBLE_GATHERING`/fact-cache env would otherwise change both the
  task list and the facts.
- `PATH` is pinned to the standard system directories, always - a module that
  fails `get_bin_path` names every directory it searched, so the developer
  shell's PATH (this box's carries a random AppImage mount point) would make
  the recording differ from every replay.
- The docker daemon selectors (`DOCKER_HOST`, `DOCKER_CONTEXT`, `DOCKER_CONFIG`,
  `DOCKER_TLS`, `DOCKER_TLS_VERIFY`, `DOCKER_TLS_HOSTNAME`, `DOCKER_CERT_PATH`,
  `DOCKER_API_VERSION`) are cleared, always - they decide which daemon a
  `docker_*` module talks to, so an inherited `DOCKER_HOST` makes a case run
  against a different daemon than its recording (issue #1611: real ansible
  connected to rootless podman during the capture gate and succeeded where the
  recording had failed). Unset, both engines use `/var/run/docker.sock`; a case
  that needs a specific (for example unreachable) socket pins it in its own
  `playbook.yml`'s `environment:`.
- The transcript is **stdout followed by stderr**, captured to separate files
  and concatenated. A `2>&1` capture is not reproducible: python's stdout is
  block-buffered when redirected, so real ansible's stderr lands in one block
  after stdout while krikri's stream is line-buffered and interleaves.
- Normalize the scratch directory to `<WORK>` and, besides that, only the values
  that move between two runs of the SAME engine (each one is a spec in
  `test/unit/divergence_transcript_test.cr`, and each replacement is narrow
  enough that the wording around it still has to match):
  - the ORDER of the `Valid booleans include:` enumeration: convert_bool builds
    it from a Python frozenset, so its iteration order changes with each module
    process (string hash randomization) and two real ansible runs already
    disagree. `DivergenceTranscript` sorts only that list's members;
    membership, quoting and every surrounding word still have to match.
  - the order of the `is not a valid value for debugger. Must be one of`
    choice list, another frozenset (issue #2961).
  - command/shell's `start`/`end`/`delta`, which are the module process's own
    clock, so two real runs disagree on them like the two engines do.
  - the stamp in npm's debug-log file name (`$HOME/.npm/_logs/<stamp>-debug-0.log`,
    issue #1970): npm names the log after the moment it started and repeats that
    path in the failure, so the recording could otherwise only pin the wall
    clock of its own capture. The log directory, the `-debug-<n>.log` suffix and
    the message around it are still compared.
  - the staged content path copy's diff names for a falsy `content`
    (`<DEFAULT_LOCAL_TMP>/ansible-local-<pid><rnd>/.<rnd>`, issue #2050): the
    action writes the content into a `tempfile.mkstemp(prefix='.')` file, so
    both components are per-run random. The path around it and the rest of the
    diff (the dest header, the body, `changed`) are still compared.
  - the per-task staging directory and the home it sits under
    (`<home>/.ansible/tmp/ansible-tmp-<time>-<pid>-<rnd>/source`, issue #2314):
    the shell plugin's mkdtemp name is drawn at random by either engine, and
    the home above it is the passwd entry's rather than the scratch `HOME` a
    replay runs with, so a module handed a staged copy (unarchive's
    `failed to unpack %s to %s`, its `extract_results.cmd`) could otherwise
    only replay where it was recorded. `.ansible/tmp`, the staged basename and
    every message around it are still compared.
  - the staged file a `validate:` command was handed (issue #2482):
    `<home>/.ansible/tmp/ansible-tmp-<time>-<pid>-<rnd>/.source<dest-ext>` on
    real ansible and `<dir>/.krikri-playbook-<module>-<hex>.tmp` on krikri,
    both to `<VALIDATE_TMP>`. Each engine stages the copy source at a random
    path of its own naming and then names that path in a failing validator's
    `cmd` (run_command echoes the argv it exec'd), so such a case could
    otherwise only replay where it was recorded. The command's words, its
    quoting and every result key around the path are still compared.
  - fetch_file's random suffix on a staged package download (issue #3557):
    apt's `deb:` URL (and dnf's remote-rpm path) installs the download
    staged as `<stem><rand8>.deb`/`.rpm` inside the module tmpdir above,
    and the failure message quotes that path (`dpkg ... -i <path> failed`),
    so the 8 random characters move on every run of either engine. Only
    those characters are rewritten, to `<RND>`; the tmpdir, the file stem,
    the `.deb`/`.rpm` suffix and a local `deb:` path the role names itself
    (no module tmpdir above it) are untouched and still compare.
  - the recording machine's own name in `missing_required_lib`'s
    `on <hostname>'s Python <interpreter>` text (issue #2029): both engines
    report the run machine (`platform.node()`/the target's own uname), so a
    committed recording that kept it could only replay where it was captured.
    Only that context is rewritten, to `<HOST>`; the interpreter path, the
    library name and every surrounding word are still compared.
  - the heap address in a Python function's repr
    (`<function _undef at 0x7f43b4940680>`, issue #2815): ASLR draws it
    per process, so two consecutive real runs already disagree. Only the
    address is rewritten, to `<ADDR>`; the function name, the words around
    it and the rest of the chain are still compared.
  - the parenthesized tail of a MySQL connect failure against a blackholed
    TEST-NET-1 address, `(timed out)` vs `([Errno 113] No route to host)`
    (issue #2844): the last hop's ICMP is intermittent, so the same real
    engine alternates between them between two runs on the same host. Only
    those tails are rewritten, to `(<MYSQL_CONNECT_RACE>)`, and only inside
    the 2003 connect-failure wording: a stable errno such as a refused
    port's `[Errno 111]` still compares, and an EMPTY tail (the message loss
    #2844 fixed) still fails.
- A case whose trigger lives in the RUNNING process's environment rather than in
  the play (issue #1643: the synchronize module's `get_bin_path` probe only fails
  when no rsync is on PATH, and the play's `environment:` keyword reaches only
  the module process) pins it in `env.txt`, one `NAME=value` per line with `#`
  comments allowed. Capture and replay both apply it through
  `Krikri::DivergenceCase.env_overrides`, so the recording and every replay
  agree. Keep the pin absolute and machine-independent (a nonexistent directory
  for "not installed"), never a copy of the developer's PATH.
- A case whose trigger is the process umask (a module's newly created file is
  0666 & ~umask, issue #2545's archive dest mode) pins it in `umask.txt`, one
  octal value like `002`. Both capture and replay apply it to the engine child
  only - never to the suite process - through `Krikri::DivergenceCase.run_command`,
  so a developer's own shell umask can neither make nor mask the divergence.
- A case may not mutate the machine: everything it writes stays inside the
  scratch tree, and `--check`/read-only modules are used wherever the real role
  would touch system state. Cases that genuinely need package/service/crontab/
  pip mutation live in `live/cases.txt` instead.

## Interpreter pin (inventory.ini)

Real ansible prints a `Host ... is using the discovered Python interpreter`
warning that krikri cannot reproduce (it has no interpreter to discover, and
the message's docs URL even differs between the 2.19 and 2.21 spellings). It is
on `KNOWN_MISSING.md`'s unmatchable list, so a case that executes modules ships
an `inventory.ini` pinning the interpreter on the `[local]` host:

```ini
[local]
localhost ansible_connection=local ansible_python_interpreter=/usr/bin/python3
```

That silences the discovery path in both engines and keeps the transcript
machine-independent. The `[local]` host var is the placement both engines
resolve identically - a play-level `vars:` pin is not enough (both engines do
honour one, but only the host pin also reaches ansible's implicit localhost
when a play names no inventory host).

## Adding a case

1. Reproduce the issue locally against real ansible.
2. Copy the role's failing YAML in verbatim (`roles/` + the play that runs it),
   changing only what localhost/scratch paths require.
3. `bin/krikri-capture-case` it, add `NOTES.md`, then add its replay `it` in
   its own file, `test/integration/divergence_cases/<issue>-<slug>.cr`. The
   suite requires that directory by glob, so one case is one file: a branch
   capturing a case never edits a shared list, and two branches landing
   together cannot conflict on it. The suite fails when a case directory has
   no such file or a file names no directory, so nothing is silently skipped.
4. Run `scripts/minitest.sh test/integration/divergence_corpus_test.cr`.
