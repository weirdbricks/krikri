# The target-side bridge binary (`krikri-ssm-pipe`).
#
# The framing and both pumps live in the published `ssm-pipe-bridge` shard
# (weirdbricks/ssm-pipe-bridge); this entry point exists because the binary
# keeps the name krikri itself chose: `SsmRsyncRsh` uploads it into the
# target's staged plugins and runs it as the session's command, and the upload
# name, the staging-prune globs, the release tarball, build.sh's stamp and the
# pre-commit entry list all spell it `krikri-ssm-pipe`. It also pulls in
# krikri's own ETXTBSY spawn retry (src/krikri/process_spawn_retry.cr) before
# the bridge forks the remote command: the controller writes and runs
# executables concurrently, and the shard, being a library, cannot depend on
# that monkey patch.
require "./src/krikri/process_spawn_retry"
require "./src/krikri/child_signal_defaults"
require "./src/krikri/gc_warning_guard"
require "ssm-pipe-bridge"

exit SsmPipeBridge.run(ARGV)
