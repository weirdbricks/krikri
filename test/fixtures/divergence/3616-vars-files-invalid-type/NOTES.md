# #3616 - non-string scalar vars_files rejected with native type name

- Issue: https://github.com/weirdbricks/krikri/issues/3616


Real rejects a non-string vars_files value at play start with `Invalid \`vars_files\` value of
type 'int'.` plus Origin and the field help text; scalar strings are accepted (other case).
