# 3618-filter-map-format-bare

Issue: https://github.com/weirdbricks/krikri/issues/3618

Class: map_format availability

What diverged: map_format is a nephelaiio.plugins collection filter, not a core filter; krikri dispatched it unconditionally instead of failing `No filter named 'map_format'.` when no filter_plugins supplies it.
