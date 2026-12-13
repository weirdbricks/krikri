# #2786 - debug `var:` with a `{{ }}` template runs it instead of failing as untrusted

- Issue: https://github.com/weirdbricks/krikri/issues/2786

**What diverged.** Real hands debug's `var:` to `evaluate_expression` after
task-arg finalization. Only a literal argument or a bare reference to a
trusted variable stays trusted; a template that BUILDS its text (`{{ 'foo' }}`,
`{{ foo | upper }}`, a variable whose own value is a template) produces an
untrusted string, and the engine refuses it with a three-segment
`<<< caused by >>>` chain plus the trusted-sources footer, rc 2. krikri
templated `var:` like any other task param, so the template ran and the
already-rendered result was looked up.

**Fixture.** One play with the two failing template shapes, the trusted
`{{ foo }}` bare reference (which real finalizes to `bar` and then reports as
an undefined expression), a bare `var: foo`, a literal word, a variable whose
own value is a template, and a templated `msg:` control. A second play
supplies `var:` through `module_defaults:`. `expected.out` is real
ansible-core 2.21.6.
