- Issue: https://github.com/weirdbricks/krikri/issues/3856
- Class: remote tmpdir-creation ENOSPC buried in krikri's tmpdir wording

The stubbed SSH target is reachable, but the remote tmpdir-creation command
(the sh-plugin mkdtemp the upload path's probe runs) fails with ENOSPC.
ansible-core 2.21.6's `ActionBase._make_tmp_path` surfaces the remote stderr
VERBATIM as the unreachable msg (`No space left on device` branch:
`output = result['stderr']`); krikri instead embedded that stderr inside its
own "Failed to create temporary directory. ..." wording, so the two were only
substring-equivalent, not byte-equivalent.

The stub `fakebin/mkdir` prints the ENOSPC line to stderr and exits 1; the
playbook's `ansible_ssh_executable: ./local-ssh` runs every remote command
through it, so both engines hit the same failing mkdtemp. The msg quotes no
command or generated directory name, so nothing here is volatile. The
UNREACHABLE booking exits 4 (`exit_code.txt`).