# #3616 - vars_files shape wrapping and nested candidate list

- Issue: https://github.com/weirdbricks/krikri/issues/3616


`vars_files: a.yml` is wrapped as one candidate by real Play.get_vars_files and loaded;
a nested list picks the first existing candidate. Pins both shapes.
