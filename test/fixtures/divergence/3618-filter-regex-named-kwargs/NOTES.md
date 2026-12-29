# 3618-filter-regex-named-kwargs

Issue: https://github.com/weirdbricks/krikri/issues/3618

Class: Regex filter named kwargs

What diverged: regex_replace did not honor pattern=/replacement= kwargs and regex_search treated a kwargs-only call as a positional pattern instead of reporting the missing required `regex` positional argument.
