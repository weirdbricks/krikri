# #3729 - Shell.quote_if_needed/quote_arg diverge from shlex.quote (Unicode \w)

- Issue: https://github.com/weirdbricks/krikri/issues/3729
- Class: structured-output gap (the failure result's `cmd` field) - the
  executed argv was identical; only the reported command string differed.

**What diverged.** `community.general.dpkg_divert` probes the diversion
state with `run_command([dpkg-divert, "--listpackage", path],
check_rc=True)`. For a path that is not absolute the probe fails, and
run_command's failure `cmd` field renders the argv with `_clean_args` -
each word through Python's `shlex.quote`. `shlex.quote` compiles its
safe-character class with `re.ASCII`, so a Unicode path is quoted:
`/usr/bin/dpkg-divert --listpackage 'é'`.

Krikri's `Shell.quote_arg` (used by `DpkgDivertCommand.listpackage_command`
for both the probe and the reported `cmd`) matched its safe class with
`\w`, which Crystal/PCRE2 compiles with UCP: Unicode letters and digits
were treated as safe and left bare, so krikri reported
`/usr/bin/dpkg-divert --listpackage é`.

The same predicate family also treated space/tab as safe in
`Shell.quote_if_needed` (word-split injection wherever a value is
embedded as one flag value, e.g. firewalld's `--zone=`) and returned the
empty string bare instead of `''`. Both are fixed by matching
`shlex.quote`'s ASCII-only safe set (`[A-Za-z0-9_@%+=:,./-]`, empty
quoted) in `quote_if_needed` and `quote_arg`, and by routing the
firewalld zone embedding through `Shell.quote_arg`.

**Fixture.** The issue's minimal repro verbatim (localhost, real
dpkg-divert, `path: "é"`, `state: present`): dpkg-divert rejects the
non-absolute filename (rc 2) before any diversion is touched, so the
case mutates nothing and runs in-process. The transcript pins the fatal
line's `cmd` field (`--listpackage 'é'`), the msg/rc/stderr shape and
the PLAY RECAP. `env.txt` pins the collections tree (the scratch HOME
hides the user's) and silences this box's CryptographyDeprecationWarning
(the same pin 0007-unstorable-engine-objects carries).