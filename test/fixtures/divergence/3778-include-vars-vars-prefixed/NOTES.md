# #3778 - include_vars: vars/-prefixed path searches extra vars/vars/ paths

- Issue: https://github.com/weirdbricks/krikri/issues/3778
- Class: failure message's "Searched in:" list (tier 2) plus a tier-1
  resolution gap when a `vars/vars/` candidate exists

## What diverged (live-verified against ansible-core 2.21.6)

Ansible's `path_dwim_relative_stack` (dataloader.py) skips the `vars` dirname
join when the source already starts with `vars/` (`source_root != dirname`).
krikri still prepended `vars` to every root and also searched the synthetic
role `vars/` root with the full `vars/...` source, producing extra
`<role>/vars/vars/...`, `<role>/tasks/vars/vars/...` and `<play>/vars/vars/...`
entries in the `Searched in:` list, and loading a file from `vars/vars/` when
real ansible fails.

## Fix

For a `vars/`-prefixed include_vars source, `resolve_include_vars_path` omits
the synthetic vars-dir roots, and `include_vars_file_not_found_message` emits
one candidate per base without the `vars/` join.

## Case

The issue's role task `include_vars: "vars/missing.yml"` with no matching
file; `expected.out` is `bin/krikri-capture-case`'s capture from ansible-core
2.21.6.
