# 3627 - whole-template free-form module args parsed as key=value

- Issue: https://github.com/weirdbricks/krikri/issues/3627
- Class: module-arg parsing edge (whole-template free-form string args)

## What diverged

Real ansible runs parse_kv on the raw unrendered string before templating, so
`debug: "{{ 'msg=fromvar' }}"` splits at the first `=` into key `{{ 'msg` and
fails with Unsupported parameters for (debug) module. krikri treated the whole
`{{ }}` string as whole-template args and executed it instead.
