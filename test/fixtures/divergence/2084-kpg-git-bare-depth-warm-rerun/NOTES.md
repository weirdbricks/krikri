# #2084 - kpg:git: the warm re-run over a bare shallow clone dies in the git module

- Issue: https://github.com/weirdbricks/krikri/issues/2084
- Playbook: `krikri-playbook-generator`'s `000003-multi-hostname-happy`
  (play #3.1, task "Git #3.1"), from the generator round that filed the
  issue, krikri 0.9.3287 at commit fcb319c6a282
- Class: behavioural bug - a task ran on one side only (krikri `ok`,
  ansible failed)

## What diverged

The task clones bare (`bare: true`) with `depth: 28` and a non-default
`remote: wibhes`. The first run clones fine on both engines; the
generator's warm re-run then takes the update path, where real's
`git.py:fetch()` reaches `get_head_branch()` and dies:

`fetch()` is the only `get_head_branch()` caller that does not pass
`bare=` (`git.py:925`), so it reads `<dest>/.git/HEAD`. A bare clone has
no `.git` directory at all - its HEAD sits at `<dest>/HEAD` - so
`head_splitter()` returns None and the module dies on the uncaught
AttributeError in `branch.startswith('-')`, before any fetch. krikri
resolved `<dest>/.git` for the bare case, read the real HEAD, fetched,
and reported `ok: Already up to date`, so the play and the recap counters
diverged (`ok=15` vs `ok=14 ignored=1`).

## Fix

`plugins/git.cr` mirrors the two halves of real's shape:
`get_head_branch()` takes `bare` explicitly (only `fetch()` passes
`bare: false`, as real does) and `repo_path_of()` now answers `<dest>/.git`
even when nothing exists there, so the missing head ref raises
`HeadBranchUnreadable` and the plugin reports ansible-core 2.21's
module-crash result instead of fetching.

`plugins/git.cr` also emits the `--diff` payload the generator's runs
compare (`>> Newly checked out <sha>` for the first run's checkout),
which is issue #2083's fix, not this one - captured here because it is
half of what the round's transcript contains.

**Fixture.** The generator's git task verbatim (every module param,
`bare:`/`depth:`/`remote:`/`gpg_allowlist:` included), run twice to stand
in for the round's cold clone and warm re-run, with `--diff` in
`flags.txt` because that is how the generator invokes both engines (the
first run's checkout line is half the divergence). `delegate_to`,
`delegate_facts` and the `when:` gate are dropped - the failure precedes
anything host-specific and the case runs on localhost. The
generator-supplied `/opt/kpg-fixtures/repo.git` is stood in by a local
repo with two commits and pinned author/committer dates, so the sha the
checkout line names is the same on every capture and replay.
`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.
