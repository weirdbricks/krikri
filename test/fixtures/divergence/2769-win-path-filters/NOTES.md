# #2769 - win_basename/win_dirname/win_splitdrive missing

- Issue: https://github.com/weirdbricks/krikri/issues/2769
- Class: core filter plugins (os/ntpath path filters)

**What diverged.** ansible-core registers `win_basename`, `win_dirname` and
`win_splitdrive` in `ansible.plugins.filter.core`, each wrapping the same
function in Python's `ntpath` module (`partial(unicode_wrap,
ntpath.basename)`, and so on). krikri had no such names, so a template using
one failed outright: `Syntax error in template: No filter named
'win_basename'.` where real ansible rendered the Windows path component.

**Why ntpath matters.** These filters parse their operand with Windows path
rules even though the filter runs on the control node, so the drive colon,
both separators and the UNC grammar have to be applied regardless of which OS
krikri runs on. `win_splitdrive` additionally returns the pair as a list.

**Fixture.** The issue's own three expressions against a `C:\x\y.txt` path,
adapted only to `localhost`. `expected.out` was captured from real
ansible-core 2.21.6 with `bin/krikri-capture-case`: `y.txt`, `C:\x`, and the
`["C:", "\\x\\y.txt"]` list.
