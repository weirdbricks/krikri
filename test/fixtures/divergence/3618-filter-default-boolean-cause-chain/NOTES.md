# 3618-filter-default-boolean-cause-chain

Issue: https://github.com/weirdbricks/krikri/issues/3618

Class: default/d boolean validation chain

What diverged: On the engine-first path the invalid boolean argument was folded into the plugin wrapper line instead of producing the chained cause record with `Origin: <unknown>` and the offending value.
