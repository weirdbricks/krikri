# Issue #3556

- Issue: https://github.com/weirdbricks/krikri/issues/3556
- What diverged: `v is version_compare('4.2.1', operator='<')` with `v` a
  control character (`\x01`) evaluated true in krikri (ok) while real
  ansible-playbook failed the task with "Version comparison failed: '<' not
  supported between instances of 'str' and 'int'". krikri's LooseVersion
  parser dropped unmatched spans instead of keeping them as string components
  like Python's `re.split(r'(\d+ | [a-z]+ | \.)', vstring, flags=re.VERBOSE)`.
- Fix: `FilterCore.loose_version_components` now keeps every non-empty piece
  except literal dots (shared with `version_sort`), and the duplicate
  `KrikriJinjaFilters.compare_versions` delegates to FilterCore.
