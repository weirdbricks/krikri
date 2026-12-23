# #3225 - debug var= free-form spelling drops the template-error warning

- Issue: https://github.com/weirdbricks/krikri/issues/3225

**What diverged.** Under `--check`, an undefined variable passed through
debug's free-form `var=name` spelling printed the inline error marker but
no `[WARNING]: Encountered 1 template error.` block on stderr, because the
warning's Origin scan only recognized the `var:` mapping-key form. Real
ansible points the Origin at the free-form module argument's start token
(the `var` text), column 10 on the role's line.

**Fixture.** The role's failing task (`debug: var=virtualbox_version`) is
copied verbatim and adapted to localhost. `expected.out` is real
ansible-core 2.21.6.
