# 3618-filter-selectattr-select-leniency

Issue: https://github.com/weirdbricks/krikri/issues/3618

Class: select/selectattr argument validation

What diverged: selectattr with no attribute silently passed the list through instead of `Missing parameter for attribute name`; a numeric attribute was not reported as a missing dict attribute; select with a non-string test name was treated as truthy instead of failing test-plugin load.
