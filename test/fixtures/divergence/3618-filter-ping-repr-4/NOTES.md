# 3618-filter-ping-repr-4

Issue: https://github.com/weirdbricks/krikri/issues/3618

Class: Python repr of floats in literal task args

What diverged: RoleBoolKeywords.python_repr rendered Float64 values with Crystal's `to_s`, so a literal float list passed through module args (ping data: [1.0e-5]) stringified as `1.0e-5` instead of Python's `1e-05`.
