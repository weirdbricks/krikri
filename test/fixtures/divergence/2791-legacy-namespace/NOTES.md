# #2791 - `ansible.legacy.debug:` skipped as an unimplemented plugin

- Issue: https://github.com/weirdbricks/krikri/issues/2791
- Class: behaviour (the task ran at all where krikri dropped it and exited 4)

**What diverged.** A task written `ansible.legacy.debug:` is the same
builtin action in real ansible - the `ansible.legacy.` namespace is the
pre-collections plugin lookup, so the loader strips the prefix and searches
the legacy paths (playbook/role `library/` dirs, then ansible-core's own
plugin package) and runs builtin debug. Real answered `ok` with the given
`msg` (`ok=1`, exit 0). krikri resolved the spelling to nothing, printed
`skipping: [localhost]`, warned `Task 'legacy debug' uses unimplemented
plugin: ansible.legacy.debug` and exited 4. `ansible.legacy.copy:` and the
other builtins failed the same way.

**Why.** `resolve_module_name` only chased `ansible.builtin.`/
`ansible.legacy.` spellings through the `ansible_builtin_runtime.yml`
redirect table, and `MODULE_ALIASES` carried `ansible.legacy.*` keys for a
handful of modules only (command/shell/raw/systemd_service/...), so a
legacy spelling of any other builtin matched nothing. The fix maps
`ansible.legacy.<leaf>` onto the builtin plugin of the same leaf, then onto
the builtin redirect chain real tries last-ditch (`ansible.legacy.gem:` ->
community.general.gem, live-verified vs 2.21.6), never a third-party
collection's search path (real refuses `ansible.legacy.docker_compose_v2:`).

**Fixture.** The issue's repro playbook verbatim. `expected.out` was
captured with `bin/krikri-capture-case` from real ansible-core 2.21.6.
