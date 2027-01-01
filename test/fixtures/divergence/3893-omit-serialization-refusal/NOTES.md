# #3893 - to_json/to_nice_json/to_yaml/to_nice_yaml serialize the omit sentinel

- Issue: https://github.com/weirdbricks/krikri/issues/3893

**What diverged.** `to_json`/`to_nice_json`/`to_yaml`/`to_nice_yaml` handed the
`omit` global to `KrikriJinja.to_json_any`, whose `OmitValue#to_json_any`
returns krikri's internal sentinel string. Real ansible's `'tagless'` JSON
profile refuses `_OmitType` and PyYAML has no representer for `<<Omit>>`, so
all four filters hard-fail (at any nesting depth) where krikri silently
serialized the sentinel.

**Fix.** Refuse `OmitValue` in `json_serialization_value` and in the YAML
pre-dump check with real's own filter-plugin failure block.
