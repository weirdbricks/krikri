# #3613 - mixed-text task arguments render datetime with ISO T instead of str() space

- Issue: https://github.com/weirdbricks/krikri/issues/3613
- Task: a `to_datetime` value interpolated inside mixed-text task arguments
  (`debug: msg`, `copy: content`) rendered its isoformat JSON form
  (`2023-01-01T01:02:03`) instead of Python's `str(datetime)`
  (`2023-01-01 01:02:03`). A whole-span `debug: msg` and `to_json` keep the
  isoformat form (their JSON result/serializer), while whole-span `copy:
  content` and `.j2` template interpolation use `str()`.

**What diverged.** `JinjaDateTime`'s `str_output?` marker lived on a
reopened `ExpressionEvaluator#evaluate_output` in `krikri_jinja_filters.cr`;
the require cycle parsed that patch before `expression_evaluator.cr`, whose
own `evaluate_output` then replaced it, so mixed-text task args never enabled
the str context in `krikri-playbook`. Whole-span `copy: content` also took
`to_json_any`'s isoformat branch when ansible's str-typed option coercion
calls Python `str()`. This case pins mixed-text debug/copy, whole-span
debug/copy, `.j2` template mixed/whole and the `to_json`/`string` filter paths
against ansible-core 2.21.6.
