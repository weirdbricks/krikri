# #2595 - ansible.builtin.git's result shapes and argument handling

- Issue: https://github.com/weirdbricks/krikri/issues/2595
- Module: `ansible.builtin.git`
- Class: behaviour + result shape (invented result keys, a missing
  `remote_url_changed`/`submodules_changed`, wrong failure wording, and
  arguments real honours that krikri rejected)

## Where this came from

The issue is the kpg-playbook coverage review: `git` came back divergent in 5
of 211 runs over five weeks, and the recorded run directories were gone. The
shapes were re-derived instead: every git code path in
`plugins/git.cr` was replayed by hand against ansible-core 2.21.6 (its
`ansible/modules/git.py` read alongside), one minimal playbook per path -
clone/update/no-change, `update: no`, `clone: no`, check mode with and without
`--diff`, `force:`, `depth:`, tags/branches/annotated tags, `separate_git_dir:`,
`archive:`, submodules, `verify_commit:`, `umask:`, `name:`/`executable:`,
unreachable and non-repo destinations, a broken `.git` pointer, an empty
repository, and the local-modifications / checkout-reset / verify failure
legs. The divergences that reproduced are all below; everything else already
matched byte for byte.

## What diverged (krikri vs real 2.21.6)

Result keys:

- every successful exit carried a krikri-only `msg` (`Cloned repository`,
  `Repository updated`, `Already up to date`, `Repository already exists
  (update: no)`, `Repository information retrieved (clone: no)`, `Would clone
  repository (check mode)`, `Would update repository (check mode)`,
  `Would create archive (check mode)`, `Archive created`, `Archive up to
  date`). git.py's success result has no `msg` at all - the only one it ever
  books is `Local modifications exist in the destination: <dest>` on the
  reset it ran for `force: yes` - and that one krikri replaced with its own
  text;
- the update paths (check mode and real) dropped `remote_url_changed`, which
  real always sets (false when unchanged, null when git cannot report the
  URL);
- the check-mode / `clone: no` ls-remote exit dropped `before` (real's
  `result.update(before=None)` runs before every branch, so it is null);
- a submodule init/update never reported `submodules_changed: true`;
- `separate_git_dir:` relocation dropped `git_dir_before`/`git_dir_now`, and
  in check mode krikri exited early with a `Would relocate ...` result
  (changed) where real only books changed internally, recomputes it in its
  check-mode update branch and answers the ordinary check-mode update - with
  `git_dir_before`/`git_dir_now` absent and `.git` untouched;
- `before`/`after` on an empty repository were null: get_version() ignores
  `git rev-parse HEAD`'s exit code, so real reports the literal `HEAD` git
  prints before failing.

Failure wording and fields:

- `verify_commit:` failures lost the verify command's `rc`/`stdout`/
  `stderr`/`*_lines` (fail_json passes them);
- `archive:` failures were reworded: real's msg is exactly `Failed to perform
  archive operation` with the archive/dest/err text in `details` (`... using
  <dest> directory.Error: <err>`, no space), and an unsupported extension is
  `Unable to get file extension from archive file name : <path>` with the
  `Please specify archive as filename with extension. File extension can be
  one of ['tar', 'tar.gz', 'zip', 'tgz']` details;
- a HEAD checkout whose `reset --hard origin/<branch>` fails said `Failed to
  checkout branch <branch> HEAD`; only the checkout itself carries the
  ` HEAD` suffix, the reset says `Failed to checkout branch <branch>`. The
  reset also ran with a trailing `--` (git parses it as the pathspec
  separator, changing the failure text and the command's meaning);
- a dest whose `.git` is a pointer file naming no directory fell through to a
  clone (`fatal: destination path ... already exists`); real's
  get_repo_path() fails the task with `Current repo does not have a valid
  reference to a separate Git dir or it refers to the invalid path` and the
  cause in `details`.

Arguments and command lines:

- `name:` (the documented alias for `repo:`) was not mapped, so the task
  failed `Missing required parameter: repo`;
- `depth: 0` was passed through as `--depth 0` and git rejected it; git.py
  reads depth as an int and tests `if depth:`, so 0 means no shallow clone;
- a relative `dest:` was not made absolute, so the local-modifications
  messages and the archive `details` named the relative path;
- the `type: path` options (`dest:`, `archive:`, `key_file:`,
  `executable:`, `separate_git_dir:`) were only `~`-expanded;
  AnsibleModule runs `os.path.expanduser(os.path.expandvars(value))`, so
  `dest: $HOME/x` cloned for real and landed in a literal `$HOME` directory
  for krikri;
- krikri runs commands as `git -C <dest>`; real's clone() runs with
  `cwd=dest_dirname`, so a RELATIVE `repo:` path resolves against dest's
  parent directory (real fails there) instead of the controller's cwd. Not
  pinned in this transcript - a relative repo path's wording depends on what
  else sits in the cwd's ancestors (a `GIT_CONFIG_*`-carrying shell made the
  branch probe fail too), so it is pinned in-process by
  `test/integration/git_test.cr` instead;
- the reported `cmd` of a clone/remote-add/refspec-fetch/ls-remote failure was
  a hand-joined string: unquoted for the latter three, and quoted with the
  shell's `'\''` spelling instead of Python's `'"'"'` (basic.py's
  `_clean_args` runs every argv element through `shlex.quote`);
- an `executable:` value was resolved to an absolute path in the reported
  cmd; git.py uses `params['executable']` verbatim (`git clone ...`, not
  `/usr/bin/git clone ...`);
- `depth:`+`single_branch:`+a branch clone dropped the duplicate `--branch`
  git.py really appends twice;
- `accept_newhostkey:` with an ssh client that rejects
  `-o StrictHostKeyChecking=accept-new` printed nothing; real collects
  `Your ssh client does not support accept_newhostkey option, therefore it
  cannot be used.` (on successes and failures alike), and with no ssh on the
  module's PATH real fails the task instead;
- a bad `umask:` was reported before a missing git binary and before a
  broken dest pointer; git.py resolves git_path and runs the ssh probe first,
  then the umask check, then the dest block.

`get_head_branch()` also split the head ref on every `/` where head_splitter()
keeps the last of three parts; that one is a behavioural failure of its own
and is pinned by the sibling case `2595-git-slash-branch`.

## Case

Every fixture repository is rebuilt inside the case tree by a
`check_mode: false` shell task with pinned commit metadata, so every sha the
transcript prints is stable. Submodule clones pin `GIT_ALLOW_PROTOCOL: file`
in the task's `environment:`, because git's CVE-2022-39253 hardening refuses
file-protocol submodule clones by default (krikri and real hit the identical
error without it, but that is not what this case is about). `bin/ssh` stands
in for a pre-OpenSSH-7.5 client for the `accept_newhostkey:` warning task; the
task puts that directory first on its own PATH. `inventory.ini` pins the
interpreter (the discovery warning is unmatchable by design), and
`expected.out` is `bin/krikri-capture-case`'s capture from ansible-core
2.21.6.

## Deliberately not pinned here

- The archive re-run's failure `details` names the throwaway archive real
  writes under `tempfile.mkdtemp()` (a random path either engine draws fresh
  per run), so only the first-run failure is pinned.
- `verify_commit:` with a `gpg_allowlist:` mismatch needs a GPG key, and a key
  generated per capture has a fresh fingerprint in the text; its field shape
  is pinned in-process by `test/integration/git_test.cr` instead.
- The real ssh:// clone/fetch transcript is only observable over an ssh
  remote (the `$GIT_SSH`/`$GIT_SSH_COMMAND`/`$GIT_SSH_OPTS` construction itself
  is pinned in-process by `test/integration/git_test.cr` and
  `3188-git-ssh-batchmode`) - see `test/fixtures/divergence/live/cases.txt`.
