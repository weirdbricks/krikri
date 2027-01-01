# #3896: filter_core: bigint_log truncates its 53-bit mantissa where CPython rounds to nearest

Issue: https://github.com/weirdbricks/krikri/issues/3896

`FilterCore`'s overflow-path `bigint_log` took the top 53 bits of a BigInt
with a plain shift, dropping the low bits instead of rounding the mantissa
to nearest-even like CPython's `_PyLong_Frexp`. `(2**1329 - 1) | log` and
`(2**1329 - 1) | log(10)` drifted one ulp from real ansible-core 2.21.6.

PLAY [localhost] ***************************************************************

TASK [log rounded big int] *****************************************************
ok: [localhost] => {
    "msg": 921.1926029641673
}

TASK [log10 rounded big int] ***************************************************
ok: [localhost] => {
    "msg": 400.06886423743106
}

PLAY RECAP *********************************************************************
localhost                  : ok=2    changed=0    unreachable=0    failed=0    skipped=0    rescued=0    ignored=0   

