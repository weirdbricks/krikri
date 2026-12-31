# #3767 - `subelements` with an empty field list reports the wrong error

- Issue: https://github.com/weirdbricks/krikri/issues/3767

**What diverged.** `subelements([])` pre-initialized the field name to `""`,
so the final list-type check reported `the key '' should point to a list, got
{'a': [1]}`. Real ansible-core 2.21.6 leaves `subelement` unbound when the
field list is empty and raises `UnboundLocalError`, printed as `cannot access
local variable 'subelement' where it is not associated with a value`.

**Fixture.** The issue's minimal playbook; the failing task aborts the play.
