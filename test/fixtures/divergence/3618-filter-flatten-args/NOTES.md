# 3618-filter-flatten-args

Issue: https://github.com/weirdbricks/krikri/issues/3618

Class: flatten filter arguments

What diverged: flatten treated false levels as None (flattening everything), accepted a string level instead of raising `'>=' not supported between instances of 'str' and 'int'`, and ignored unknown kwargs.
