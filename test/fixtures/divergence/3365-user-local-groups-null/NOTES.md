# Issue #3365: ansible.builtin.user local modify with `groups: null`

**What diverged.** real's modify_user_usermod gates the whole supplementary-
group block on `groups is not None`, so an explicit `groups: null` does no
group work at all. krikri's local modify path (#local_group_commands) read the
demoted params hash directly, so the explicit null reached it as "" - the
"clear every membership" spelling - and it issued one `lgroupmod -m` per
current membership and reported changed, where real reports a no-op. The
non-local path (#group_membership_flags) already used the null-aware
#given_param; the local path had drifted from it.

The libuser tools are stubs that echo their argv, and `getent` is stubbed to
fake one supplementary membership for root, so the pre-fix `lgroupmod -m`
dels are visible in the transcript without touching any real account. real
never calls getent on this path.
