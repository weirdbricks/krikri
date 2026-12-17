# #3001 - template validate spawn error lost its "Module failed:" segment

- Issue: https://github.com/weirdbricks/krikri/issues/3001
- Class: tier 2 structured output - `[ERROR]` error-chain segment.

## What diverged

Template's `validate:` command runs inside the copy MODULE that template's
action plugin delegates to, so a missing validator fails through
`run_command`'s OSError `fail_json(exception=...)`. Real renders the generic
`Module failed.` middle segment:

    [ERROR]: Task failed: Module failed: Error executing command: [Errno 2] No such file or directory: b'/no/such/plain'

The other validate-bearing modules (copy, lineinfile, blockinfile, replace,
assemble) already rendered `Module failed:`; template's `task_error_chain`
branch fell through to its bare action-level collapsed chain.

## The case

The issue's task YAML verbatim, adapted to run against localhost, with its
`t.j2`. `expected.out` is real ansible-playbook 2.21.6's transcript.
