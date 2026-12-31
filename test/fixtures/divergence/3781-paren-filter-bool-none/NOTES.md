Issue: https://github.com/weirdbricks/krikri/issues/3781

The hand-rolled leading-paren and paren filter-head fallbacks rendered the
inner literal with evaluate() and re-parsed the text, turning Python's
True/False/None into strings so `((true) | length)` answered 4 instead of
failing with ansible's length-filter TypeError.
