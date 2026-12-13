# yum_repository: failure shapes, path handling and configparser crashes

- issue: #2580
- role context: kpg-playbook discovery, `yum_repository` divergent in 8 of 228
  rows over the last five weeks (3.5%)
- parity target: ansible-core 2.21.6
- task: `ansible.builtin.yum_repository`, all reposdirs redirected under the
  case's own scratch tree (nothing under /etc is touched)

## What diverged

- **`reposdir` is a `type: path`** argument, so `~/repos` and `$VARS` are
  expanded before the module body's existence check - real answers
  `Repo directory '<expanded>' does not exist.`, krikri echoed the literal
  `~/repos`.
- **`save()` failures are `fail_json`**, not an uncaught plugin exception:
  `msg="Problems handling file '<dest>'."` plus `details=str(ex)`, and (for the
  write branch only) `exception=ex`, so the [ERROR] block reads
  `<msg>: <errno>`. krikri crashed with `Plugin execution failed: Error opening
  file ...`, and silently created a missing parent directory with `mkdir_p`
  where real fails with `[Errno 2]`.
- **A dest that is a directory** parses as empty (real only reads
  `if os.path.isfile(dest)`) and fails at write time with `[Errno 21] Is a
  directory`; `state: absent` on such a dest is an unchanged ok. krikri
  crashed trying to read it.
- **Removing the last section** from a read-only reposdir is
  `msg="Cannot remove empty repo file <dest>."` + `details` (no exception
  kwarg, so the [ERROR] block carries the msg alone). krikri crashed with
  `Error deleting file`.
- **configparser read errors are uncaught module crashes**:
  - a duplicate `[section]` -> `While reading from '<file>' [line  N]: section
    'x' already exists`
  - a line that is not `key = value` (here: content before any section header)
    -> `File contains no section headers.\nfile: '<file>', line: 1\n'...'`

  krikri ignored both and rewrote the file. The `line` field is right-justified
  to two columns (`[line  5]`), which is part of the pinned text.
- **An unparseable symbolic `mode:`** (`bogus`) fails with
  `msg="mode must be in octal or symbolic form"` and
  `details="bad symbolic permission for mode: bogus"`, plus the dest's stat
  block; krikri silently ignored the chmod failure and reported ok.

`dups/dup.repo` and `bad/bad.repo` are the case's seeded input files.

## Corpus fit

Every task fails (or, for the directory-shaped dest, is a no-op) exactly as
real answers, and each one's registered `msg`/`details` is echoed with a
`debug` task so both the [ERROR] block and the result dict are compared. The
read-only-reposdir half needs an unprivileged run (root ignores 0555), so the
replay `it` skips as root, like issue #2672's chown case.

`expected.out` is a fresh capture from ansible-core 2.21.6 over this directory
(`<WORK>` stands in for the case's scratch directory):

    bin/krikri-capture-case test/fixtures/divergence/2580-yum-repository-error-shapes
