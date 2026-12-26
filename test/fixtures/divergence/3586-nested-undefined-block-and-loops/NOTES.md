# #3586 - undefined values nested in a variable are printed as raw templates or None in block tags and with_flattened

- Issue: https://github.com/weirdbricks/krikri/issues/3586
- Task: block-tag text, `with_flattened:`/loop sources and `with_indexed_items:`
  over variables whose leaves are templates bottoming out at an undefined name
- Class: tier 1 behaviour (silently wrong value or skipped task instead of the
  missing name's failure; wrong loop item shape)

**What diverged.** A strict block-tag render left a deferred container leaf's
raw `{{ bad }}` text in the output, and `with_flattened:` handed block-tag and
complex `{{ }}` sources to the lenient hand-rolled evaluator instead of the
strict render. `with_indexed_items:` dropped a scalar/None source instead of
enumerating it as one `[0, value]` pair. A block `{% set %}` now keeps its
single output chunk's native type, and unknown tests in block tags are no
longer scanned as variable names.
