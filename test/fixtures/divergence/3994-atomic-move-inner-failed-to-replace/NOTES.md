# #3994 - atomic_move: inner-ladder failures re-raise raw errors instead of basic.py's "Failed to replace ..."

- Issue: https://github.com/weirdbricks/krikri/issues/3994
- Module: `community.crypto.openssh_keypair` (reaches `BasePlugin#atomic_move`)
- Real: `/run/lock` filled to ~12 KB free with an existing destination, so
  the 16384-bit RSA key's cross-device stage copy fails ENOSPC inside
  basic.py's inner ladder, which wraps it as
  `Failed to replace '<dest>' with '<src>'.` chained to the OSError.
- krikri before the fix re-raised the raw Crystal error
  (`write (...): No space left on device`) through the generic
  "Plugin execution failed" crash.
- The task needs a host filesystem filled to ENOSPC, so the replay is a
  live row (`live/cases.txt`); the wording and chained cause are pinned
  in-process by `base_plugin_atomic_move_test.cr`.
