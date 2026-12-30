# #3633 - copy dest that is a plain string '[]' crashes with String object has no attribute startswith

Issue: https://github.com/weirdbricks/krikri/issues/3633

A whole-span `{{ }}` rendering the text `[]` whose structured value is a
string rides `NON_STRING_PARAM_PREFIX` to keep it distinct from an empty list
on the strings-only wire. The executor's copy/assemble dest-expand crash
checks decoded that marker as a native non-string literal and emitted
`'String' object has no attribute 'startswith'`; real ansible sees a Python
str and copies to the ordinary relative path `[]`.
