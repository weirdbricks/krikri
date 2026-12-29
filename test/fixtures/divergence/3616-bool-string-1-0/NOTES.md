# #3616 - boolean() rejects quoted '1.0' while accepting native float 1.0 and 't'

- Issue: https://github.com/weirdbricks/krikri/issues/3616


convert_bool.py's string tables contain t/f but not '1.0'/'0.0'; only a native YAML
float 1.0/0.0 converts. krikri's string table wrongly accepted "1.0"/"0.0" as bool
keywords (diff/check_mode/ignore_errors/etc).
