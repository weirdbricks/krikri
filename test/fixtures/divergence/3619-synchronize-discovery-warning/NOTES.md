# #3619 - controller-side synchronize setup validation dropped discovery warning/facts

- Issue: https://github.com/weirdbricks/krikri/issues/3619
- Class: output gap - synchronize's controller-side module-setup validation
  never stamped the first-module interpreter-discovery fact/warning

**What diverged.** Real `ansible.posix.synchronize` runs its action plugin's
`_execute_module` after path munging, so the module payload build performs
interpreter discovery and stamps `discovered_interpreter_python` plus the
discovery warning on the first module result - even when the module's own setup
validation (a bad bool, a bad `mode`, an unsupported option) then fails.
krikri validates those controller-side and returned a final result without
calling `stamp_interpreter_discovery`.

**Fixture.** The harness runs `-i localhost,` (explicit inventory, unpinned
interpreter), so real discovers on localhost. A first-task bad `dirs:` bool
fails module setup and is ignored/registered, then dumped with `debug: var: r`.
`ANSIBLE_DEPRECATION_WARNINGS=False` isolates the separate ansible.posix
collection-release deprecation trailer.
