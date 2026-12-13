# #2289 - ryandaniels.connectivity_test: `package:` on a virtual name in check mode

- Issue: https://github.com/weirdbricks/krikri/issues/2289
- Role: `ryandaniels.connectivity_test` (ubuntu, round round29938538)
- Class: check-mode output gap - the failure text and its keys differ

**What diverged.** The role's `Install dependent packages in Debian based
machines` task (`package: {name: '{{ item }}', state: present}`, looping over
`netcat`, `iproute`, `gawk`) failed the `netcat` item differently under
`--check`:

```
ansible: [ERROR]: Task failed: Module failed: '/usr/bin/apt-get -y -o
         "Dpkg::Options::=--force-confdef" ... --simulate install 'netcat'' failed:
         E: Package 'netcat' has no installation candidate
krikri:  [ERROR]: Task failed: Module failed: No package matching 'netcat' is available
```

ansible's registered result carried `rc`, `stdout`, `stderr`, `stdout_lines`,
`stderr_lines`, `cache_updated` and `cache_update_time`; krikri's was the bare
`{"changed": false, "msg": ...}`.

**Why.** `netcat` is a purely virtual apt name on ubuntu (as it is on this
box): the cache has no entry of its own, only providers
(`netcat-openbsd`/`netcat-traditional`) whose providing version IS their
candidate version. apt.py's `package_status()` therefore answers
`version_installable=True` and lets the name through to
`apt-get ... --simulate install`, which never auto-selects a provider and
fails rc 100 with `E: Package 'netcat' has no installation candidate` - the raw
`install()` failure ansible reports.

krikri's `package:` check-mode branch ran the simulate first and then guessed
which requested name the failure was about, falling back to apt.py's "No
package matching" wording whenever no name matched. A provider-bearing virtual
name never matches (it is deliberately skipped, see issue #790), so the
provider case - and any apt-get failure apt.py's cache resolution cannot
explain, e.g. a broken repo - was reported as a resolution miss, losing the
command, rc and both streams. The `state: latest` check-mode branch did not
even fail: it fell through to the changed/already-at-latest verdict.

**Fixture.** The role's task from `tasks/main.yml:19` verbatim, with two
local-run adaptations: the role's own `proxy_env: []` default is inlined (so
no role checkout is needed) and the play targets localhost. `--check` keeps the
case from mutating anything; `gawk` is the only item apt could still install,
so it registers as `changed` in both engines.

The transcript needs an apt archive that knows `netcat` as a virtual name with
providers (`apt-cache showpkg netcat` lists them) and a `gawk` that is not
installed yet, which is how the round's host looked. `expected.out` was
captured with `bin/krikri-capture-case` from real ansible-core 2.21.6.
