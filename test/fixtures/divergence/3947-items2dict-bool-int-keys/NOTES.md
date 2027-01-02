# #3947 - items2dict bool/int key collision and bool key type

- Issue: https://github.com/weirdbricks/krikri/issues/3947

**What diverged.** `items2dict` builds a Python dict, so CPython collapses
Python-equal keys (`True == 1 == 1.0`, `False == 0 == 0.0`) and keeps the
first key object. krikri stored the bool key through `str()` (`"True"`) and
never looked up the existing key for equality, so `True` and `1` survived as
two entries and the JSON wire key read `"True"` instead of `"true"`.

**Fixture.** The issue's repro: a bool and int key collide (last value wins,
first key `True` stays), then a bool key alone renders as JSON `"true"`.
`expected.out` is real ansible-core 2.21.6.
