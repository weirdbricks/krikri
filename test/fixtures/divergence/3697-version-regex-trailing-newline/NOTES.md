# 3697 - strict/semver version regexes reject a trailing newline that Python $ accepts

- Issue: https://github.com/weirdbricks/krikri/issues/3697
- Class: version test parser anchor semantics

## What diverged

`STRICT_VERSION_RE` and `SEMVER_RE` anchored with `\z`, which requires the
very end of the string. Python's `$` (used by distutils StrictVersion and
`ansible.utils.version.SEMVER_RE` with `re.match`) also matches just before a
single trailing newline, so real ansible renders `True` for `'1.0\n'` and
`'1.2.3\n'`, while krikri failed both with `invalid version number` /
`invalid semantic version`.

## The case

The issue's playbook verbatim. `expected.out` is real ansible-playbook 2.21.6's
transcript, captured with bin/krikri-capture-case.
