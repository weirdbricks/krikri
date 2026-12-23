# #3274 - looped include_tasks: with a missing file prints an extra fatal line

- Issue: https://github.com/weirdbricks/krikri/issues/3274
- Class: extra output line (per-host fatal result for a looped include_tasks:)

**What diverged.** A role's `tasks/main.yml` loops `include_tasks:` over
`missing.yml`. Real ansible-core 2.21.6 prints only the `[ERROR]` block after
the task banner; krikri additionally printed
`fatal: [localhost]: FAILED! => {...}` after it. The sibling looped include
failure handlers already suppress the fatal line; the missing-file handler
did not.

**Fixture.** The issue's own role and playbook verbatim, adapted to run
against localhost.

`expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`, from this directory.
