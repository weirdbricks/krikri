# #3281 - bare module names bypass FQCN-only parameter wire branches

- Issue: https://github.com/weirdbricks/krikri/issues/3281

**What diverged.** `parse_module_params` guarded several supported modules
with their FQCN alone (`ansible.builtin.find`, `ansible.builtin.assert`,
`ansible.builtin.set_fact`, `ansible.builtin.debug`, `ansible.builtin.fail`)
while other branches matched bare spellings or used `split('.').last`. A
task whose resolved name stays bare - here a playbook-adjacent `library/find.py`
shadows the builtin for the bare `find:` key - took the generic comma-joined
wire instead of `find`'s native list wire. A list member containing a comma
(`paths: ["a,b"]`) was split into two paths where real ansible kept one.

**Fix.** Normalize the module name once at the top of `parse_module_params`
to its short leaf name and use that normalized name for every wire-format
guard (and for the matching ad-hoc assert check). The container list
constants now hold the short names they are matched against.

**Fixture.** A minimal localhost play whose playbook library shadows bare
`find:` with a small Python module echoing the `paths` list it receives.
`expected.out` is real ansible-core 2.21.6.
