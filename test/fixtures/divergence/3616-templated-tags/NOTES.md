# #3616 - templated play/task tags are rendered before tag matching

- Issue: https://github.com/weirdbricks/krikri/issues/3616


`tags: "{{ t }}"` with play var t=mytag must select the task/play under --tags mytag.
Tag templating happens at play start against play-level vars; task tags in krikri were
stored as raw template text so the tag filter never matched.
