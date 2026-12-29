# #3614 - assert whole-template list/None emits no delimiters deprecation

- Issue: https://github.com/weirdbricks/krikri/issues/3614

Real's finalize_task_arg resolves a top-level whole-template `that:` list
before conditional validation, and strips empty/None results before the
conditional-as-template deprecation, so neither prints the templating-
delimiters warning; an item-level template still does.
