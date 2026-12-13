# #2163 - a malformed apt configuration kills the apt module at its own `import apt`

- Issue: https://github.com/weirdbricks/krikri/issues/2163
- Role: claranet.apt 1.1.0 (ubuntu), round round29935706
- Class: output text - the task fails on both engines, with a different
  message and a different result dict

**What diverged.** The role's own `99ansible` template renders
`Unattended-Upgrade::Origins-Pattern` as a quoted apt value with the YAML
list's own double quotes still inside it:

```
Unattended-Upgrade::Origins-Pattern "[ "origin=Debian, codename=..., label=Debian-Security" ]";
```

which apt's configuration parser rejects ("Extra junk after value"), so every
apt invocation on that host is broken. Real ansible reported the module's
own crash:

```
[ERROR]: Task failed: Module failed: E:Syntax error /etc/apt/apt.conf.d/99ansible:21: Extra junk after value
fatal: ... => {"changed": false, "msg": "Task failed: Module failed: E:Syntax error ..."}
```

while krikri printed apt-get's CLI failure - apt's own `E: ` spelling, plus
`cmd`/`rc`/`stdout`/`stderr` keys - and an extra
`[WARNING]: Updating cache and auto-installing missing dependency: python3-apt`
after the recap.

**Why krikri had it wrong.** Real apt.py's first statement is its
module-level `import apt`, before `AnsibleModule` is even constructed.
python-apt parses `/etc/apt/apt.conf` and every `apt.conf.d` part while
importing (`apt_pkg.init_config`), so the malformed part raises
`apt_pkg.Error: E:Syntax error ...` there - and `apt_pkg.Error` is a
`SystemError` subclass, which slips through the module's own
`try: import apt / except ImportError` and kills the module with nothing but
that exception's text. krikri's `python3 -c 'import apt'` probe saw the same
failure and read it as "python3-apt is not installed": it emitted the
auto-install warning, ran the `apt-get update` prefetch and reported that
command's failure shape (`fail_json` from `run_command(check_rc=True)`)
instead of the module crash.

**Fix.** `AptLockRetry#apt_python_apt_import` classifies the probe instead of
answering yes/no: an `ImportError`-classed traceback still means missing
bindings (real's auto-install path), any other exception class carries the
exception's own text as `crash`. `plugins/apt.cr` mirrors real's ordering by
checking it first - before every argument check - and fails the task with
`Task failed: Module failed: <exception>` and no other retvals. The
auto-install stage reuses that same probe answer instead of paying a second
round trip.

**Fixture.** The failing task is copied verbatim, with the three role vars
it interpolates supplied at their defaults and the play pointed at localhost.
The malformed configuration the role's template renders is written into the
scratch tree and handed to both engines through the task's own
`environment: APT_CONFIG=`, because a corpus case may not write
`/etc/apt/apt.conf.d`; python-apt and the apt CLIs both read the file from
there at start-up, and the task dies before any package operation, so no host
state is touched. The junk line is the role's own
`Origins-Pattern` rendering (its file is shorter here than the round's 21
lines because the fixture supplies the vars directly). `expected.out` was
captured with `bin/krikri-capture-case` from real ansible-core 2.21.6.
