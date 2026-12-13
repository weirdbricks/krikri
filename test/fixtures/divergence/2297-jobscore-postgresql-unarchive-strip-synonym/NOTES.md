# #2297 - jobscore.postgresql: `unarchive:` with `extra_opts: ['--strip=1']` also given `mode:`

- Issue: https://github.com/weirdbricks/krikri/issues/2297
- Role: `jobscore.postgresql` (ubuntu, round round29938983)
- Class: behavioural bug - the task failed where ansible's succeeded

**What diverged.** The role's `Get postgresql source code` task
(`tasks/install.yml:61`) unpacked its downloaded tarball fine under
ansible and failed under krikri:

```
ansible: ok: [testhost]
krikri:  [ERROR]: Task failed: Module failed: Unexpected error when accessing
         exploded file: [Errno 2] No such file or directory:
         b'/tmp/postgresql-18.3/postgresql-18.3/'
         Origin: roles/jobscore.postgresql/tasks/install.yml:61:3
```

The cold run stopped there, so the whole `install.yml` rest (configure, build,
install, service) never ran; every later cold/warm block difference in the
issue follows from it.

**Why.** The task asks for `extra_opts: ['--strip=1']`, tar's synonym for
`--strip-components=1`, plus `owner:`/`group:`/`mode:` - and `mode:` is what
makes unarchive.py's post-extraction attribute pass walk
`handler.files_in_archive`. Real builds that list by running
`tar --list --show-transformed-names` with the task's own extra_opts, so tar
applies the strip while LISTING and the pass sees the flattened members
(`configure`, `src/`, ...), all present under dest.

krikri's `unarchive` plugin only recognized the `--strip-components` spelling
when it stripped the member list for its own attribute pass, so it kept the
wrapper dir member `postgresql-18.3/` and tried to `find`/chown
`dest/postgresql-18.3/`, which the extraction (correctly stripped) never
created - unarchive.py's own "Unexpected error when accessing exploded file."
failure. GNU tar also accepts any unambiguous abbreviation of the long name
(`--strip-c=1`, `--stri=1`) and the option/value split across two elements,
so `strip_option?` now matches every one of those spellings, and the split
form's value is kept out of the positional member-name filter.

**Fixture.** The role's task verbatim apart from local-run adaptations: the
play targets localhost, the release URL is replaced by an identical
wrapper-dir tarball the playbook builds in place (no network), and the role's
`postgresql_tmp_dir` lives under `playbook_dir`. `--strip=1` stays exactly as
the role writes it. The role's `owner:`/`group:` (`postgres`, which this host
has no account for) are dropped because `mode:` alone reaches the same
post-extraction attribute pass - any of the three is enough to make
unarchive.py walk `files_in_archive`. `expected.out` was captured with
`bin/krikri-capture-case` from real ansible-core 2.21.6.
