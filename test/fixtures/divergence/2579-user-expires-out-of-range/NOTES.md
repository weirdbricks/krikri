# #2579 - ansible.builtin.user: expires outside the platform time_t

- Issue: https://github.com/weirdbricks/krikri/issues/2579

**What diverged.** `expires` is `type: float`; real's `User.__init__`
calls `time.gmtime()` on it and fails `Invalid value for 'expires' None:
<str(e)>` (OverflowError text past time_t, OSError `[Errno 75]` inside
it). krikri's float-to-int truncation silently produced no `-e` flag and
created the account, and the shared argspec float checker rejected
non-string float literals outright.

Both cases fail before any account lookup, so no stub is needed.
