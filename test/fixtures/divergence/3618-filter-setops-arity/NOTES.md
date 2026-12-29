# 3618-filter-setops-arity

Issue: https://github.com/weirdbricks/krikri/issues/3618

Class: Filter argument binding (set operations)

What diverged: union/intersect/difference/symmetric_difference accepted a missing second set or extra positional args instead of ansible-core's Python signature errors (`union() missing 1 required positional argument: 'b'`, `union() takes 3 positional arguments but 4 were given`).
