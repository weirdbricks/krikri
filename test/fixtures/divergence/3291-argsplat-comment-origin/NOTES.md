# #3291 - argsplat warning Origin under a trailing YAML comment after the module key

- Issue: https://github.com/weirdbricks/krikri/issues/3291

**What diverged.** A block-style module args scalar with a YAML comment after
the module key colon (`ansible.builtin.copy: # comment`) had its argsplat
warning Origin reported on the module key line at the comment's column instead
of on the next value line at the scalar's column. YAML comments require
whitespace before the `#`, so the block-value probe now matches that shape.
The quoted inline scalar's Origin stays at the opening quote's column.

**Fixture.** A minimal localhost play exercising both shapes. `expected.out`
is real ansible-core 2.21.6.
