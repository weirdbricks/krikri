# #3616 - lazy variable recursion error Origin

- Issue: https://github.com/weirdbricks/krikri/issues/3616
- Task: recursion error escaping a lazy variable carries the defining Origin
  of the variable value token as a fourth cause stanza.
- Class: tier 1 behaviour (missing caused-by stanza/Origin)

Note: displaying the attached origin requires the cross-owner
finalization_errors.cr chain-stanza change reported with this fix.
