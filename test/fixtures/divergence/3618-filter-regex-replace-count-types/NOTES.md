# 3618-filter-regex-replace-count-types

Issue: https://github.com/weirdbricks/krikri/issues/3618

Class: Regex count argument typing

What diverged: regex_replace count/mandatory_count ignored Python index-protocol validation: string/float counts were silently treated as 0 instead of raising TypeError, and bool True was not treated as 1.
