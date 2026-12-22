# 3193 - community.general.make must not run gmake through a wrapper bash shell

- Issue: https://github.com/weirdbricks/krikri/issues/3193
- Role: `tehtbl.dotfiles` warm round (`logs___1797903518`); symptom #3187
- Task: `run make` (`community.general.make`, target `all`)

**What diverged.** Real `community.general.make` runs gmake through
`run_command`, i.e. `Popen` with `cwd` and argv and no shell. krikri built
`cd '<chdir>' && gmake ...` and handed it to `LocalExecutor`, which spawned
`/bin/bash -c`. On Ubuntu's sshd sessions bash sources `~/.bashrc` for that
non-interactive wrapper, so its stderr and exports (e.g. `LC_ALL`) landed in
gmake and every recipe shell. Here `BASH_ENV` triggers the same non-interactive
bash startup file on admin hosts where Ubuntu's `SSH_SOURCE_BASHRC` does not
apply; `bashrc` prints `FROM_BASHRC`, which real emits only from gmake's two
recipe shells while krikri emitted it once more from the wrapper.

**Fix.** `plugins/make.cr` passes the gmake argv and cwd to `remote_exec`;
`LocalExecutor.exec` gained direct argv + `chdir` execution, so no wrapper
shell starts around gmake. `expected.out` was captured with
`bin/krikri-capture-case` from ansible-core 2.21.6.
