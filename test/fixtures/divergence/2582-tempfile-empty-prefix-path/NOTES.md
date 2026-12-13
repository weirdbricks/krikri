# #2582 - tempfile built every name with the "ansible." prefix and only
# half-resolved `path:`

- Issue: https://github.com/weirdbricks/krikri/issues/2582
- Task: ansible.builtin.tempfile with `prefix: ""` / `prefix: ~`, `path:`,
  `path: ~`, `$VAR` in `path:`, and a TMPDIR that is relative or missing

**What diverged.** Four independent name/path decisions, all visible in a
registered result without any random bytes:

1. An explicitly empty prefix (`prefix: ""`, and equally `prefix: ~`, which
   basic.py's check_type_str turns into `''` for an option that has a
   default) still produced a file named `ansible.<random>`: krikri folded ""
   back to its "ansible." default. Real passes the empty prefix to
   tempfile.mkstemp, whose _sanitize_params only substitutes its own template
   for a None, so the name is the 8 random characters plus the suffix.
2. `path: ~` left `module.params['path']` at None (the option has no default,
   so the type check skips it) and real used the default temporary directory;
   krikri read the demoted "" as an empty path and created the file in the
   playbook directory instead.
3. `path:` goes through os.path.expandvars before expanduser, so `$TFDIR` /
   `${TFDIR}` from the task's `environment:` reach mkstemp expanded. krikri
   never expanded them, and created (or failed) under a literal `$TFDIR`
   directory.
4. With no `path:`, real uses tempfile.gettempdir(): TMPDIR/TEMP/TMP first,
   each accepted only after a probe write succeeds, then /tmp, /var/tmp,
   /usr/tmp, cwd, with the winner abspath'd. krikri passed TMPDIR straight to
   Crystal's Dir.tempdir, so a relative TMPDIR produced a relative result
   path and a TMPDIR that did not exist (or was not writable) failed the task
   where real silently fell back to /tmp.

The playbook masks the 8 random characters - the only bytes two runs may
legitimately differ on - and pins the shape around them plus every resolved
directory. Tasks that fall back to the default temporary directory pin TMPDIR
in the task's own `environment:` rather than leaning on the harness's, whose
own TMPDIR (the spec suite repoints it at a per-run scratch tree) would
otherwise leak into the transcript and make the recording unreplayable.
