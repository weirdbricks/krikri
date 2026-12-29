# #3614 - plugin cause chains in when/until/changed_when/failed_when

- Issue: https://github.com/weirdbricks/krikri/issues/3614
- Task: filter/test plugin failures in when:, until:, changed_when: and
  failed_when: must shorten the middle clause stanza to the wrapper without
  its detail and emit the chained cause record (hash's unsupported hash
  type, reverse's `'int' object is not iterable` under the
  `argument must be iterable` wrapper, comment's Origin `<unknown>` block,
  items2dict's list-of-dictionaries refusal).

**What diverged.** Conditional plugin failures kept the full detail inline on
the caused-by stanza and dropped the third `<<< caused by >>>` record;
changed_when/failed_when also had no cause plumbing, and items2dict was
missing from PluginFailure.chained_cause?.
