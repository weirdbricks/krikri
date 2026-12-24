# #3424 - iptables tcp_flags bigint not-iterable crash

- Issue: https://github.com/weirdbricks/krikri/issues/3424

`non_iterable_kind` in `src/krikri/argspec_validator.cr` had no
bigint-marked-string arm, so a too-wide-for-Int64 `tcp_flags:` value
fell through as a plain string and krikri reported the collected
"dictionary requested" error. Real ansible-core 2.21.6 sees a Python
int: `_validate_sub_spec`'s membership test raises TypeError straight
out of `ArgumentSpecValidator.validate`, surfacing as
`Task failed: Module failed: argument of type 'int' is not iterable`.
`expected.out` captured from real ansible-core 2.21.6 via
`bin/krikri-capture-case`.
