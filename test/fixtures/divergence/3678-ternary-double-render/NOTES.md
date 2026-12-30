# 3678 - scalar ternary branch rendered twice, re-running side-effecting lookups

- Issue: https://github.com/weirdbricks/krikri/issues/3678
- Class: engine, variable_substitutor expression evaluation

## What diverged

`render_via_jinja_container_safe` evaluated a ternary expression once through
`render_via_jinja_value` (to detect a container result) and then, for a scalar
result, re-rendered the whole expression through `render_via_jinja_text`. The
chosen branch's side-effecting `lookup('pipe', ...)` therefore ran twice on
the mixed-text path, while ansible-core 2.21.6 runs it once.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.
