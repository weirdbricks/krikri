# #2002 - lean_delivery.java: a with_first_found candidate after the match still reads its fact

- Issue: https://github.com/weirdbricks/krikri/issues/2002
- Role: `lean_delivery.java` (rocky, round round29931858)
- Class: output gap - a whole INJECT_FACTS_AS_VARS deprecation block missing

**What diverged.** The role's "Perform tarball install" task resolves its
included task file through a `with_first_found:` dict term whose `files:`
list names a deprecated top-level fact on its THIRD entry:

```yaml
        - files:
          - '{{ java_distribution }}_{{ java_binary_type }}.yml'
          - '{{ java_binary_type }}.yml'
          - '{{ ansible_os_family }}.yml'
```

The second entry (`tarball.yml`) is the one that exists, so krikri stopped
templating at that match and never read `ansible_os_family` from the third.
Real ansible templates the whole candidate list in one templar call before
it looks for any of them on disk, so it read the third entry and printed the
`INJECT_FACTS_AS_VARS` block Origin'd there
(`tasks/Linux/system.yml:11:13`).

**Fix.** `TaskExecutor#resolve_first_found` renders every candidate first and
only then walks the search paths, so a fact named by a candidate past the
match is still read (one block per task, at the first candidate naming it -
the whole list is one templating operation in both engines).

**Fixture.** The failing task is kept verbatim (its block wrapper too), with
the block's `become: true` dropped so it runs against localhost. The matched
`tasks/Linux/install/tarball.yml` asks `debug` instead of the role's own
mkdir/unarchive pair, which needs a real host; only the include's resolution
matters for the divergence. `expected.out` was captured with
`bin/krikri-capture-case` from real ansible-core 2.21.6.
