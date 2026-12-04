# 2324 - a block-scalar flag reached a bare `when:` as the string "False\n"

- Issue: https://github.com/weirdbricks/krikri/issues/2324
- Role: `gwerlas.system` (ubuntu), split off issue #2322's verification round
- Task: `Storages - Forbid the root filesystem as a mount point`
  (tasks/storages.yml:12, under the block's `when: system_manage_storages`)

## What diverged

`defaults/main/feature-flipping.yml:8` builds the block's flag as a `|`
block scalar:

```yaml
system_manage_storages: |
  {{
    (
      system_storages_partitions +
      system_storages_vg +
      system_storages_lvol
    ) | length > 0
  }}
```

so the default's raw value is a multi-line `{{ ... }}` **ending in a
newline**. Jinja's lexer drops exactly one trailing newline sequence from the
template source before parsing (`keep_trailing_newline` defaults to false and
ansible-core never turns it on), so to Ansible that template's whole AST is
still ONE output node: the flag is the real bool `false`, and the `Storages`
block is skipped whole.

This engine's whole-span verdict (`Rerender.whole_span_exact?`) still demanded
the raw text with no surrounding whitespace at all, so the trailing newline
made the value "mixed text": the flag arrived at the bare `when:` as the
STRING `"False\n"`, which ansible-core 2.19+'s strict conditional check
rejects:

```
[ERROR]: Task failed: A 'when' expression failed: Conditional result (True)
was derived from value of type 'str' at
'<WORK>/roles/gwerlas.system/defaults/main/feature-flipping.yml:8:25'.
Conditionals must have a boolean result.
```

Real ansible skipped the task; the divergent run failed there and skipped
everything after it (the round's `class:` named that task as missing).

## What this case pins

The `Storages` block's `when:` and its first task, verbatim from
tasks/storages.yml, over the two defaults the block reads (the block scalar
and the three empty storage lists) - trimmed into a copy of the role so the
task names carry the `gwerlas.system : ` prefix the round reported. `become:
true` is dropped (a corpus case runs unprivileged; the assert touches
nothing). The block's remaining tasks only load facts and mount what the
empty lists describe, so they are left out.

The trailing task shows the flag itself: pre-fix, `debug: var=` printed
`"False\n"` (the same losing-the-type mechanism at a second call site, the
native-typing path `Rerender.whole_span_structured` feeds); post-fix both
engines print the bool.

`expected.out` is real ansible-core 2.21.6's transcript, captured with
`bin/krikri-capture-case` (never from krikri).
