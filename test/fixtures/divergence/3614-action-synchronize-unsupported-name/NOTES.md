# #3614 - synchronize Unsupported-parameters message used the written spelling

- Issue: https://github.com/weirdbricks/krikri/issues/3614
- Class: error text (action-plugin argument validation)

**What diverged.** krikri printed `Unsupported parameters for (synchronize)
module: moed...`; real 2.21.6 + ansible.posix 2.2.2 prints the loaded plugin's
`_load_name`: `Unsupported parameters for (ansible.posix.synchronize) module:`.

**Fixture.** Minimal localhost task with a bogus option. The inventory pins
the interpreter so real's module run adds no discovery warning;
`ANSIBLE_DEPRECATION_WARNINGS=False` isolates the separate ansible.posix
collection-release deprecation trailer.
