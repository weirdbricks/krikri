# 3162 - mcgrof.bootlinux's set_fact evaluates
# `((getent_on_group.values() | first).values() | first).keys() | first`
# where the first value of the registered dict is the bool `changed`, so
# `.values()` fails on a bool. krikri's plain-chain operand walk stopped
# before the call parens, read `getent_on_group.values` as a missing dict
# key, and reported "object of type 'dict' has no attribute 'values'" over
# the engine's correct bool type.
# Issue: https://github.com/weirdbricks/krikri/issues/3162
