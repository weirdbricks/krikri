# 3618-filter-commonpath-nonsequence

Issue: https://github.com/weirdbricks/krikri/issues/3618

Class: Filter argument validation (commonpath)

What diverged: commonpath leaked a Crystal JSON cast failure for a non-sequence operand and did not reject non-string elements with Python's os.path/commonpath wording (`|commonpath expects sequence, got <class 'str'> instead.`, `expected str, bytes or os.PathLike object, not int`).
