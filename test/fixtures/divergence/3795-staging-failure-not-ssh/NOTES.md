- Issue: https://github.com/weirdbricks/krikri/issues/3795
- Class: remote staging failure misclassified as an SSH transport failure

The stubbed SSH target is reachable, but its staging `mkdir` fails with a
read-only filesystem. Real ansible-core 2.21.6 reports Ansible's
temporary-directory creation failure and exits UNREACHABLE; krikri instead
prefixed the remote command's stderr with `Failed to connect to the host via
ssh:`.

The `ansible-tmp-<time>-<pid>-<random>` directory name in the recorded command
is volatile. The existing corpus normalization collapses only names followed by
another path separator, while this failure names the directory in its final
`echo` as well; the case therefore keeps the stable wording and command shape
and records the volatile name with the corpus's `<RND>` marker.