# #2883 - a recursed symlink entry's own mode is not a change

- Issue: https://github.com/weirdbricks/krikri/issues/2883
- Module: `ansible.builtin.file` (`state: directory`, `recurse: true`, `mode: 0755`)
- Class: behavioural bug (task result differs: warm `ok` on real, `changed` on krikri)

**What diverged.** `baztian.java` (round29955127, ubuntu, warm phase) runs
`file: path=/usr/share/man/man1 state=directory recurse=true mode=0755`
before installing Java. The cold run installs `openjdk-11-jdk`, whose man
pages land as symlinks (`man1/jar.1.gz -> /etc/alternatives/jar.1.gz`), so
the warm run's walk reaches symlink entries. Real ansible prints
`ok: [testhost]`; krikri prints `changed: [testhost]` (and the recap's
changed counter moves 0 to 1).

**Why.** A symlink's own `lstat` mode is always 0777, and krikri compared it
against the requested 0755 on every walk. Real's `set_mode_if_different`
(basic.py:882-933) only reports changed when the `lstat` mode AFTER its chmod
attempt differs from the one before it; Linux has no `os.lchmod`, so the
chmod follows the link to its target and the `underlying_stat` dance
(basic.py:899-912) restores the target's mode, leaving the link's own bits
at 0777 forever. Only `--check` returns changed before that chmod
(basic.py:894), which is why check mode already agreed (issue #1152). The
same rule makes the apply-side chmod a net no-op on real, while krikri's
`File.chmod` changed the target permanently.

**Fixture.** The failing task is the role's, verbatim except for its path.
The two preceding tasks build the shape apt leaves behind (a converged
`man1` plus `man1/foo.1.gz -> alternatives/foo.1.gz -> jvm/foo.1.gz`) because
the corpus copy helper follows symlinks, so a link shipped in the fixture
would not reach either engine as a link. `expected.out` was captured with
`bin/krikri-capture-case` from real ansible-core 2.21.6 (real prints `ok`
for the recursed task and `changed=2` for the setup).
