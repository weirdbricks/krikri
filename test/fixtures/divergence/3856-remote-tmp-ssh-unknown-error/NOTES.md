- Issue: https://github.com/weirdbricks/krikri/issues/3856
- Class: remote tmpdir-creation rc==255 misbooked as the default wording

The stubbed SSH target is reachable, but the remote tmpdir-creation command
(the sh-plugin mkdtemp the upload path's probe runs) exits 255 with a
NOT_SSH_ERROR signature on stderr, so neither engine treats it as an ssh
transport failure (ansible's ssh plugin `_handle_error` leaves a 255 whose
streams carry a signature; krikri's `connection_level_failure?` does the
same). ansible-core 2.21.6's `ActionBase._make_tmp_path` then books the
rc==255-over-ssh branch: at default verbosity, `SSH encountered an unknown
error during the connection. We recommend you re-run the command using
-vvvv, ...`. krikri instead booked it with the default "Failed to create
temporary directory. ..." wording.

The stub `fakebin/mkdir` prints a `Traceback (most recent call last):`
signature plus an error to stderr and exits 255. The msg quotes no command or
generated directory name, so nothing here is volatile. The UNREACHABLE booking
exits 4 (`exit_code.txt`).