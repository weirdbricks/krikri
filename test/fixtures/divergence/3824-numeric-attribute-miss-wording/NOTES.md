# Issue #3824

- Issue: https://github.com/weirdbricks/krikri/issues/3824
- Diverged: `{{ [{'0':'x'}] | map(attribute='0') | list }}` failed the task
  here with "object of type 'dict' has no attribute 0" where real
  ansible-core 2.21.6 fails it with
  "ansible._internal._templating._lazy_containers._AnsibleLazyTemplateDict
  object has no element 0". The same mismatch appeared for
  `sum(attribute='0')` and nested numeric segments (`map(attribute='a.0')`).
- Why: Jinja's `_prepare_attribute_parts` turns an ALL-DIGIT attribute
  segment into an integer BEFORE `Environment.getitem` runs, so a mapping's
  string key "0" is never consulted - the lookup misses and the miss marker
  carries the integer index as its name. Ansible's Marker builds its
  "object of type ... has no attribute ..." hint only for a TRUTHY name;
  the falsy `0` index falls through to Jinja's own `_undefined_message`,
  which for a non-string name prints the owner's runtime class path with
  "has no element 0". Krikri worded every numeric miss with the attribute
  shape regardless of the index's truthiness.
- Fix: the attribute-path miss wording (map/selectattr/rejectattr/sum and
  groupby's string-numeric form, via `attr_path_lookup`) now words a falsy
  `0` index as the element shape naming the owner's runtime class - the
  lazy dict/list for the container owners, "None" for a null, the plain
  builtins name for the untagged scalars - while a TRUTHY index keeps the
  attribute wording and prints the index as its int repr (`'01'` -> 1).
  groupby's literal-INTEGER-attribute branch got the same falsy/truthy
  split (it worded `groupby(1)` over a dict with the element shape, which
  real answers with the attribute shape - live-verified vs 2.21.6).

Expected transcript captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`.