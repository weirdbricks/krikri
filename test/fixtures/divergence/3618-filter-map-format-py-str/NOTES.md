# 3618-filter-map-format-py-str

Issue: https://github.com/weirdbricks/krikri/issues/3618

Class: Filter plugin boundary / Python str repr

What diverged: map_format is supplied by a playbook-adjacent filter_plugins/map_format.py; krikri's built-in copy intercepted it and its container `%s` rendering used JSON instead of Python repr (`{"a": 1}` vs `{'a': 1}`). With the built-in removed and FilterCore/KrikriJinjaFilters py_str aligned on Python repr the plugin path matches ansible-core.
