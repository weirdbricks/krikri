# 3526 - a name whose template cannot compile

- Issue: https://github.com/weirdbricks/krikri/issues/3526
- Class: output text - warning wording/count and banner differ from real ansible

## What real does (ansible-core 2.21.6)

Ansible compiles the whole name template before rendering a byte. A compile failure (unknown filter/test name, `{{ a b }}` syntax error, unclosed `{{ x`) therefore replaces the ENTIRE name with one marker carrying "Syntax error in template: ..." wording, and the warning reports exactly 1 error. Text before or after the failing span is dropped, and an earlier undefined span in the same name produces no error (the compile fails first).

## What krikri did

It rendered chunk-wise, so the failing span produced "Error rendering template: No filter named 'x'." plus a spurious "template potentially truncated" error, and the surrounding literals survived in the banner.

## Fixture

`expected.out` is `bin/krikri-capture-case`'s capture from real ansible-core 2.21.6 (PYTHONWARNINGS=ignore).
