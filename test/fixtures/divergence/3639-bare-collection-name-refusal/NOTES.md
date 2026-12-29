# 3639 - bare community module names resolve unconditionally

- Issue: https://github.com/weirdbricks/krikri/issues/3639
- Class: module-name resolution (bare non-FQCN name without a builtin-runtime redirect)

## What diverged

Real ansible-core 2.21.6's default `collections:` list is empty, so its
plugin loader skips the collection-candidate search for a bare module name
and only tries legacy paths plus the last-ditch `ansible.builtin.<leaf>`
builtin-runtime redirect. Bare `x509_certificate:` has no redirect there, so
real refuses the playbook at load (`couldn't resolve module/action`, exit 4).
krikri resolved bare names against `MODULE_SEARCH_COLLECTIONS` / bare
`AVAILABLE_PLUGINS` entries unconditionally and ran the module.

## Fix

Bare-name resolution now only follows legacy paths and the
`ansible.builtin.<leaf>` builtin-runtime redirect (matching loader.py), while
keeping the documented #499 `MODULE_ALIASES` divergence. A `collections:`
scope still resolves the bare name as real does.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.
