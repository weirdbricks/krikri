# #3604 - expression builtins, operators, slices and conditional lookups

- Issue: https://github.com/weirdbricks/krikri/issues/3604
- Task: range(), dict(), dict literals, `**`/`%`/`*` operands, unary signs,
  slicing bounds/steps, conditional escaped keys and typed dict subscripts
- Class: tier 1 behaviour (wrong value, swallowed failure or wrong error)

**What diverged.** `range()` accepted invalid arities and returned `[]` for a
zero step; `dict()` swallowed malformed iterables into `{}`/partial maps; a
quoted dict key containing `:` was split at the colon and a division by zero
was lost; `*` on non-int operands and `**`/`%` errors used the generic
operand wording; slice bounds/steps silently coerced invalid values instead of
raising Python's slice errors; conditional string escapes were not decoded for
quoted keys and method arguments, `is sequence` rejected strings, computed
`or` index keys were coerced to int, and `d.get()` stringified typed keys.
All are now evaluated/compared with ansible-core 2.21.6 semantics. Slices with
undefined/non-int bounds and whole-span typed dict subscripts (`{{ d[iv] }}`)
need krikri-jinja engine fixes, tracked in krikri-jinja #18 and #25; unary
`+true` likewise (krikri-jinja #23).
