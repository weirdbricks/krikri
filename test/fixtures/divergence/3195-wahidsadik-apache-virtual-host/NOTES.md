# #3195 - unreached old-style action: task printed its module deprecation at parse time

- Issue: https://github.com/weirdbricks/krikri/issues/3195
- Role: `wahidsadik.apache-virtual-host` (round round29965656)
- Class: extra stderr warning block after the PLAY RECAP

**What diverged.** The role's first `debug:` task failed on the undefined
`website` variable before the later `action: apt_repository repo=...` task
was ever reached. Real ansible resolves the module name of a legacy
`action:`/`local_action:` directive lazily per host when the task executes,
so the unreached task printed nothing. krikri resolved it at parse time and
emitted the `apt_repository has been deprecated` warning (and the
`deprecation_warnings=False` hint) after the recap.

**Fix.** Static legacy `action:`/`local_action:` module deprecations are now
carried on the task from parse time and emitted by the executor only once
the task is reached, with an Origin at the directive's module-name token.

**Fixture.** The failing `debug:` task and the later old-style
`apt_repository` task copied from the role's `tasks/main.yml`; `expected.out`
was captured from ansible-core 2.21.6 with `bin/krikri-capture-case`.
