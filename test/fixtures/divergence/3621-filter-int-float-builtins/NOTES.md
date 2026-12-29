# 3621-filter-int-float-builtins

Issue: https://github.com/weirdbricks/krikri/issues/3621

Class: Jinja/Python builtin int/float semantics

What diverged: the engine `float` filter rejected PEP 515 underscore
spellings and the engine `int` filter answered the default for an invalid
base instead of Jinja do_int's int(float(value)) fallback.
