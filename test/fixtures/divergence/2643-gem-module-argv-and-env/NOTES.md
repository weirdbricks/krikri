# #2643 - gem: `install_dir`, uninstall argv, and the default-gem verdict

- Issue: https://github.com/weirdbricks/krikri/issues/2643
- Module: `community.general.gem` (the module `ansible.builtin.gem`
  redirects to), `kpg_playbook`'s 2.3% divergent share
- Class: behaviour + result shape (argv parity, changed-vs-failed)

**What the round found, and what was already fixed.** Both divergent rows
in the stats db (`ts` 1794809691/1794809700, `000006-multi-gem-chaos.yml`)
are the same task pair already filed as #1345 (`gem install` argv when
`gem_source`/`build_flags` are set) and #1346 (check mode), fixed the same
day in `04677f08d`/`d4b2e886c`; every later `gem` row in that table
(2026-11-20 through 2026-12-10, 69 rows) is non-divergent. The re-review
of the module against real `gem.py` did find three remaining gaps, all
still present on current `main`, all in the *same* argv/environment
surface #1345 opened:

1. `install_dir:` reached neither `gem install` (`--install-dir <dir>`,
   appended after the user-install flag and before `--bindir`) nor
   `gem uninstall` (same flags, between `--norc` and the version/`--all`
   flag), and its `GEM_HOME=<dir>` environ_update - which real applies to
   every list/install/uninstall command but never to the
   `<gem> --version` probe - was missing entirely, so the module's own
   `gem list` idempotency probe could not see a gem the module had put in
   a private dir.
2. argv values were hand-quoted (`--source "https://..."`) where real
   prints `' '.join(shlex.quote(arg) for arg in args)`, so a plain URL or
   pattern diverged inside a failing task's `cmd`.
3. `gem uninstall` exits 0 for a gem it refuses to touch (a default or
   OS-packaged gem prints `Gem bundler-2.5.22 cannot be uninstalled
   because it is a default gem` and stays listed). Real's `main()`
   re-runs `exists()` on the uninstall's own output and fails the task
   with `Failed to uninstall gem '<name>': it is still present after
   'gem uninstall'. ...` plus that command's rc/stdout/stderr; krikri
   reported `changed`.

**Live evidence (before the fix).** ansible-core 2.21.6 +
community.general 13.2.0 on debian trixie (rubygems 3.6.7), the same
playbook run on both engines, `community.general.gem` tasks:

    TASK [remove a default gem] ***
    -fatal: [testhost]: FAILED! => {"changed": false, "msg": "Failed to uninstall gem 'bundler': it is still present after 'gem uninstall'. ...", "rc": 0, ... "stdout": "Gem bundler-2.5.22 cannot be uninstalled because it is a default gem\n", ...}
    +changed: [testhost]
    recap: changed=0 ignored=1 (real) / changed=1 ignored=0 (krikri)

    TASK [install with install_dir] ***
    -"cmd": "/usr/bin/gem install --norc --no-user-install --install-dir /tmp/gemhome --no-document /nonexistent/probe.gem"
    +"cmd": "/usr/bin/gem install --norc --no-user-install --no-document /nonexistent/probe.gem"

    TASK [latest from a private repository] ***
    -"cmd": "/usr/bin/gem install --norc --source http://127.0.0.1:1/ --user-install --no-document krikriprobe"
    +"cmd": "/usr/bin/gem install --norc --source \"http://127.0.0.1:1/\" --user-install --no-document krikriprobe"

    TASK [remove a gem seeded into a private install_dir by the gem CLI] ***
    -changed: [testhost]        (real: GEM_HOME makes `gem list` find it, then uninstalls)
    +ok: [testhost]             (krikri: no GEM_HOME, so the gem is invisible)

**Fixture.** The task shapes are the module's own documentable spellings
(a default-gem removal, an `install_dir:` install, an `install_dir:` +
`bindir:` removal) driven by `fake-gem`, a stand-in that models only what
this case pins: `list` reports bundler as an OS default gem and reports a
private-dir gem only when `GEM_HOME` is set, `install` fails the way a
native-extension build does, `uninstall` refuses the default gem with
rubygems' own line and exit status 0, and fails for the private one. That
keeps the transcript free of a real gem install (mutating, networked, and
absent from this suite's host, which has no ruby at all), while pinning
exactly the argv, the environment overlay and the verdict that diverged.
`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.

A real-gem replay of the same shapes is listed in
`test/fixtures/divergence/live/cases.txt`, because the transcript above
cannot prove what real `gem` does with those flags - the live run above
does.
