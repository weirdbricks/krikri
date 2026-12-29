# #3616 - invalid variable name in include_tasks vars

- Issue: https://github.com/weirdbricks/krikri/issues/3616


TaskInclude inherits Base._load_vars, so the include statement's `vars:` keys validate
just like task vars.
