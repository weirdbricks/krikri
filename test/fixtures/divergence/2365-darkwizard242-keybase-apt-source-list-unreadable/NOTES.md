# #2365 - darkwizard242.keybase: an unreadable apt source list in CHECK mode

- Issue: https://github.com/weirdbricks/krikri/issues/2365
- Role: darkwizard242.keybase 3.0.0 (ubuntu), round round29941459
- Class: check-mode behaviour - the task fails on real ansible and reports ok
  on krikri, so the exit code, the block count and the PLAY RECAP all diverge

**What diverged.** The round's check phase re-ran the role on the host its own
cold/warm runs had left with an apt source list apt itself refuses: two entries
for `http://prerelease.keybase.io/deb stable`, one carrying
`signed-by=/usr/share/keyrings/keybase.asc` and one without. Real ansible failed
the role's first task (`apt: name=gnupg ... update_cache=yes`) with the
exception's text and nothing else:

```
TASK [darkwizard242.keybase : Debian/Ubuntu Family | Installing gnupg]
[ERROR]: Task failed: Module failed: E:Conflicting values set for option Signed-By regarding source http://prerelease.keybase.io/deb/ stable: /usr/share/keyrings/keybase.asc != , E:The list of sources could not be read.
fatal: [testhost]: FAILED! => {"changed": false, "msg": "E:Conflicting values set for option Signed-By ..."}
```

while krikri reported `ok` for that task and went on to run the rest of the
role (its extra blocks, its `changed` repository task, and the EL-family
`when:` deprecation blocks real never reached).

**Why krikri had it wrong.** apt.py's `get_cache()` builds the python-apt cache
at the top of its `while True:` loop for every task that is not a clean-only
one, and `apt.Cache()`'s construction is what parses apt's source list. A list
apt cannot read raises `apt_pkg.Error` (a `SystemError`) right there;
`get_cache` re-creates the cache only when the text names `/var/lib/apt/lists/`
(the corrupt-index case) and `fail_json(msg=to_native(e))`s on everything else.
Nothing in krikri's apt path opened the cache: its `apt-get update` shells run
only when a cache flag asks for one, and in check mode the cache pass merely
claims "Would update apt cache" - so the broken list went unnoticed.

**Fix.** `AptLockRetry#apt_cache_open_crash` runs real's own call,
`python3 -c 'import apt; apt.Cache()'`, under the interpreter the module runs
in (falling back to real's respawn ladder). `plugins/apt.cr#execute_inner`
consults it where apt.py's `get_cache()` sits - after the `clean:` block and
before the update_cache pass - and `plugins/package.cr` at each of its three
apt entry points (the named-package/deb path, the name-less cache refresh and
the name-less upgrade), since ansible's `package:` action plugin delegates to
the same apt module. A crash lands as `get_cache`'s `fail_json` shape (`msg` is
the bare exception text, no cache keys), which is a different result dict from
the module-death shape an import-time `apt_pkg.Error` reports (issue #2163's
case). The probe also fixes a plain `apt:`/`package:` task with no cache flag,
which used to run its install against the unreadable list and report apt-mark's
failure instead.

**Fixture.** The role's failing task is copied verbatim (`install_debian.yml:4`,
the role's defaults supplied inline), pointed at localhost. The conflicting
`Signed-By` entries are committed beside the playbook as `sources.list`; because
`APT_CONFIG`'s `Dir::Etc::sourcelist` needs an absolute path, a first task with
`check_mode: false` writes that one-file config into the case's scratch copy and
the apt task hands it to both engines through its own `environment:` - the
machine's `/etc/apt` is never touched. `expected.out` was captured with
`bin/krikri-capture-case` from real ansible-core 2.21.6.
