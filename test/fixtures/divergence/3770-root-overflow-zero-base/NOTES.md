# 3770 - root filter returns Infinity on pow overflow and base=0

Issue: https://github.com/weirdbricks/krikri/issues/3770

Ansible's `root` filter (mathstuff.inversepower) calls `math.pow(x, 1.0/base)`.
Python raises OverflowError ("math range error") when the result exceeds the
float range and ZeroDivisionError ("float division by zero") for base 0;
ansible lets both propagate (only ValueError/TypeError are wrapped), so both
tasks fail and are ignored. krikri's Crystal `**` returned Float64 Infinity
and `1.0 / 0` produced infinity instead of raising, so both tasks succeeded.
