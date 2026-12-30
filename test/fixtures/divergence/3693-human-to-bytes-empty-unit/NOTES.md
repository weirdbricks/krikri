# #3693 - human_to_bytes(default_unit='') raises raw Index out of bounds

Issue: https://github.com/weirdbricks/krikri/issues/3693

Real's formatters.human_to_bytes keys the unit off `unit[0]`; an empty
default_unit raises Python's raw IndexError `string index out of range`,
which mathstuff wraps as `human_to_bytes() can't interpret the input:
string index out of range`. krikri indexed `unit[0]` in Crystal without a
guard and leaked `Index out of bounds` instead.
