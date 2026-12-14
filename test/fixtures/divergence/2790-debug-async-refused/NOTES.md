# #2790 - `debug:` accepts `async:` instead of refusing it

- Issue: https://github.com/weirdbricks/krikri/issues/2790

**What diverged.** ansible-core's `ActionBase.run` refuses `async:` for any
action plugin that never set `_supports_async` ("This action (debug) does not
support async."), so real fails the task at the action stage with rc 2. krikri
only enforced that for `wait_for_connection`; a `debug:` task with `async:`/
`poll:` ran normally and printed `ok: [localhost] => {"msg": "async-hello"}`.

**Fixture.** The issue's repro site.yml verbatim, plus the `inventory.ini`
that gives its `hosts: local` pattern a real host (the implicit localhost is
not in a `local` group). `expected.out` is real ansible-playbook 2.21.6.
