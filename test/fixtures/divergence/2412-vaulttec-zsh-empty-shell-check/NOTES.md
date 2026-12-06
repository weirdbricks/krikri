# #2412 - vaulttec.zsh: `user: shell:` from a check-mode `command:` register reports ok, not changed

- Issue: https://github.com/weirdbricks/krikri/issues/2412
- Role: `vaulttec.zsh`, task `Switch to zsh` (`tasks/main.yml` task 4)
- Class: check mode, changed-vs-ok - real ansible prints
  `changed: [testhost]`, krikri printed `ok: [testhost]` (round
  round29942630, `logs___1796556913/vaulttec_zsh/compare_check.diff`),
  leaving the PLAY RECAP one `changed` short as well.

**What diverged.** The role's task 3 (`command: which zsh`, registered as
`zsh_path`) is skipped in check mode - a check-mode `command:` still
REGISTERS a result, and that result carries `stdout: ""`. Task 4's
`shell: "{{ zsh_path.stdout }}"` therefore renders to the empty string, and
real ansible's `user` module compares shell/home/comment with
`self.<param> is not None and info[N] != self.<param>`: an empty string is
a real requested value, so it builds `usermod -s ''` and reports changed.
krikri's flag helpers treated a blank value as "not requested"
(`.presence`), produced no flags, and reported "already up to date".

**Why.** `changed_flag` in `src/krikri/plugin_helpers/user_state.cr`
skipped `desired.empty?` alongside nil, and `useradd_args` used `.presence`
for shell/home/comment. Both now distinguish "not given" (nil) from "given
as the empty string" (`given_flag`, and plain nil checks), which is what
ansible does for those three `str`/`path`-typed params. `uid`/`gid` keep
the blank-is-absent rule: their argspec is `type='int'`, where an empty
string fails argument-spec validation before the module body runs.

**Fixture.** `playbook.yml` is the role's tasks 3-4 copied verbatim apart
from `name:` (the role uses `{{ ansible_env.USER }}`, which would aim the
case at whichever account runs the suite); `root` exists on every host and
check mode writes nothing. `flags.txt` pins `--check`, which is where the
bug lived. `expected.out` is real ansible-playbook 2.21.6's transcript.
