#2587 - import_role public:/allow_duplicates:

- Issue: https://github.com/weirdbricks/krikri/issues/2587
- Class: static import_role scoping and role dedup

A private (`public: false`) import_role leaked its vars/main.yml and
defaults/main.yml into later tasks, a dict-form name
(`name: {role: myrole, rv: dictparam}`) was skipped with a warning, and
`allow_duplicates: false` on a static import was ignored (the role ran
twice). A public import of a role with a meta dependency also failed to
export the dependency's vars/main.yml.

**Verified against real ansible-playbook 2.21.6** (captured with
`bin/krikri-capture-case`): public gates the play-wide layers (the
include's own keyword, converted through real's bool table, replaces
the meta default for that occurrence), dict names resolve the inner
role with the remaining keys as role params, and the dedup gate reads
each occurrence's own role object - only an explicit
`allow_duplicates: false` collapses a later identical reach, while any
run still credits the per-host tally.
