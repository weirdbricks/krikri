# 3618-filter-ternary-none-val

Issue: https://github.com/weirdbricks/krikri/issues/3618

Class: ternary filter signature

What diverged: ternary ignored a none_val= kwarg and accepted extra positional arguments instead of reporting Python's arity error.
