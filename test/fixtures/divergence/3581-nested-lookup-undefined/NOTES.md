# #3581 - a failing nested lookup is swallowed or mis-rendered when the outer lookup has no errors=

- Issue: https://github.com/weirdbricks/krikri/issues/3581
- Task: `{{ }}` text with an undefined name nested in a lookup argument, a
  filter argument, a `~` join, or a variable whose own value is a template
- Class: tier 1 behaviour (silently wrong value or wrong failure instead of the
  inner error)

**What diverged.** The hand-rolled evaluator resolved lookup terms, keyword
arguments and filter arguments leniently, so an undefined name became another
value (or the lazy variable's template text reached the plugin). Lookup terms
and keyword values are now checked strictly like ansible's templar, and the
strict undefined probe runs over expressions with read-only lookups while the
lookup results are shared so each lookup runs once.
