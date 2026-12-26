# Issue #3549

- Issue: https://github.com/weirdbricks/krikri/issues/3549
- Role: `jkglasbrenner.environment_modules` (warm phase)
- What diverged: the role's block `when:` chains an rc guard with
  `modules_installed_version.stderr | regex_replace(...) is version_compare(...)`.
  On the warm host the probe's stderr is not a version string, so the
  LooseVersion comparison meets a string component against an int and real
  ansible fails the task with `Version comparison failed: '<' not supported
  between instances of 'str' and 'int'` (rc=2), while krikri skipped the block
  and exited 0.
- Root cause: the LooseVersion parser dropped unmatched spans instead of
  keeping them as string components (fixed in #3556), so this case now pins
  the role shape across both engines. The probe task's shell line is the only
  adaptation (deterministic non-version stderr on localhost); the role's
  `when:` line and block are copied verbatim, with the later block children
  trimmed because they reference non-core modules that load-time resolution
  rejects before the `when:` runs.
- `expected.out` was captured with `bin/krikri-capture-case` from real
  ansible-core 2.21.6, with `PYTHONWARNINGS=ignore` in `env.txt` to silence
  the capture machine's CryptographyDeprecationWarning.
