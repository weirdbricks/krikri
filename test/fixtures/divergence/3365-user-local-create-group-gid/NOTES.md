# Issue #3365: ansible.builtin.user local create with a numeric-gid group

**Audit finding, verified as already-correct parity.** real's
create_user_useradd builds its groups set with get_groups_set()'s DEFAULTS
(names_only=False), which returns the RAW entries - only the modify path asks
for names_only=True - so `groups: 27` reaches the local lgroupmod tail
verbatim, and krikri's #local_group_add_commands (which does not resolve)
matches. Locked here because the asymmetry with the modify paths (which do
resolve, see #group_membership_flags/#local_group_commands) reads like a
drifted duplicate.

The libuser tools are stubs that echo their argv, so the exact command
sequence is recorded without creating an account. No getent stub: both
engines treat `27` as a raw entry and never resolve it on this path.
