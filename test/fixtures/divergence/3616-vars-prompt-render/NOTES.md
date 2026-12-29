# #3616 - vars_prompt mapping form, templated fields and Python str(default) formatting

- Issue: https://github.com/weirdbricks/krikri/issues/3616


Real accepts a mapping form as one entry, templates name/prompt/default with play vars,
formats non-string defaults with Python str(True)/str(['a', 'b']), and warns once on
stderr when not on a terminal.
