# 3187 - make's recipe shells inherit the module's normalized locale

- Issue: https://github.com/weirdbricks/krikri/issues/3187
- Role: `tehtbl.dotfiles` (ubuntu), round `logs___1797916668`
- Task: `make install all dotfiles for users` (`community.general.make`, target `all`)

**What diverged.** Real `community.general.make` is an `AnsibleModule`, and
`AnsibleModule.__init__` always calls `_check_locale`: an unavailable locale
in the module's environment is replaced with the best parsable locale
(`C.utf8`/`C.UTF-8`/...) before `run_command` spawns gmake. Krikri only
applied that fallback to shell/command, so make's `/bin/bash` recipe shells
inherited the invalid locale and printed bash's `warning: setlocale: ...`
into stderr (the extra `/bin/bash:` lines and changed warnings in the
round's make task). The role's `.my_exports` exported `LC_ALL=en_US.UTF-8`
on a target where that locale is not generated.

**Fix.** `plugins/make.cr` opts into `module_locale_fallback?`, so an
unavailable locale is replaced like real `_check_locale` does before gmake
starts. `expected.out` was captured with `bin/krikri-capture-case` from
ansible-core 2.21.6.
