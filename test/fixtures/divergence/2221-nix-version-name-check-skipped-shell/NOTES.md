# #2221 - danielrolls.nix's nix version set_fact fails with the wrong wording in --check

- Issue: https://github.com/weirdbricks/krikri/issues/2221
- Role: `danielrolls.nix` (rocky host, round `round29936779`)
- Class: check-mode output gap (the failure is the same task, the message text differs)

**What diverged.** In `--check` the role's `shell` task that prints `nix --version`
is skipped, so the registered result's `stdout_lines` is an empty list. The next
task indexes it inside a parenthesized filter chain:

    nix_version_on_system: "{{ (nix_version_output.stdout_lines[0] | split(' '))[2] }}"

Real ansible-core fails the arg finalization with its lazy template list's own
element error
(`ansible._internal._templating._lazy_containers._AnsibleLazyTemplateList object
has no element 0`), krikri with the Jinja2 engine's plain text plus its own
`line 0: ` prefix (`line 0: list object has no element 0`). The failing task, the
recap counters and the `Origin:` block already matched; only the message text
differed.

The root cause was the empty-list index-0 probe: it only walked a plain chain
that IS the whole expression, so a chain nested inside a `(...)` group - and a
chain inside such a group that ends at the index - escaped it and the engine's
own wording surfaced instead.

**Fixture.** The role's first two tasks (`tasks/main.yml` lines 2-11) verbatim,
run with `--check` (flags.txt) because the divergence only exists where the
`shell` task is skipped. Nothing else from the role is reached: this task fails
first.
