- Issue: https://github.com/weirdbricks/krikri/issues/3856
- Class: remote tmpdir-creation rc==5 and the `, stdout output:` append

The stubbed SSH target is reachable, but the remote tmpdir-creation command
(the sh-plugin mkdtemp the upload path's probe runs) exits 5. ansible-core
2.21.6's `ActionBase._make_tmp_path` books rc==5 as `Authentication failure.`
and then appends `, stdout output: <stdout>` whenever the command's stdout is
nonempty; krikri instead booked every nonzero exit with the default
"Failed to create temporary directory. ..." wording and dropped stdout.

The stub `fakebin/mkdir` prints a banner to stdout, an error to stderr and
exits 5, so the rc==5 branch AND the stdout append are both exercised in one
transcript. The banner's trailing newline is stripped by the wrap (ansible
rstrip's the task msg; this engine strips the embedded detail), leaving
`Authentication failure., stdout output: remote staging banner`. The msg
quotes no command or generated directory name, so nothing here is volatile.
The UNREACHABLE booking exits 4 (`exit_code.txt`).