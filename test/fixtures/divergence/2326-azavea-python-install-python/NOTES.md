# #2326 - azavea.python: `apt:` on a pinned name the apt cache has never had

- Issue: https://github.com/weirdbricks/krikri/issues/2326
- Role: `azavea.python` (ubuntu, round round29939958)
- Class: output gap - the failure text and its keys differ

**What diverged.** The role's `Install Python` task
(`apt: pkg=python={{ python_version }} state=present`, `python_version:
"2.7.5-5ubuntu3"`) failed the same task differently on both cold and warm runs:

```
ansible: [ERROR]: Task failed: Module failed: No package matching 'python' is available
         fatal: ... FAILED! => {"changed": false, "msg": "No package matching 'python' is available"}
krikri:  [ERROR]: Task failed: Module failed: no available installation candidate for python=2.7.5-5ubuntu3
         fatal: ... FAILED! => {"cache_update_time": ..., "cache_updated": false, "changed": false,
                                "msg": "no available installation candidate for python=2.7.5-5ubuntu3"}
```

**Why.** apt.py's `package_status()` asks python-apt for `cache[name]` BEFORE it
looks at any pinned version, and python-apt raises `KeyError` for a name its
cache carries no versions for unless some package `Provides:` it;
`package_status` turns that into `fail_json(msg="No package matching '%s' is
available")`, carrying nothing but `changed`/`msg`. A name the cache DOES answer
for fails later, inside `install()`, with `no available installation candidate
for <spec>` and the cache keys.

`python` is the first kind here: modern Ubuntu packages no `python` at all, but
`apt-cache policy python` still prints a stub stanza (`Candidate: (none)`, empty
version table) because other packages `Depend:` on the name. krikri read that
stub as "known name, unsatisfiable pin" and took install()'s wording - the same
wrong branch `state: latest` and a wildcard pin (`python=2.*`) took, since none
of them ever asked whether the cache knows the name at all.

**Fixture.** The role's task verbatim, with the role's `python_version` default
inlined and the play targeting localhost. The replay needs an apt archive that
packages no `python` (only the stub stanza), which is how the round's host
looked; `expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.
