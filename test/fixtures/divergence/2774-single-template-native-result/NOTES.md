# #2774 - a single-expression template keeps a newline real strips

- Issue: https://github.com/weirdbricks/krikri/issues/2774

**What diverged.** A template file whose whole body is one `{{ expr }}` node
followed by a newline: Ansible's templar returns the expression's NATIVE value
from Jinja's concat (Jinja's lexer chomps the trailing newline first), and its
`_post_render_mutation` restores trailing newlines only for a `str` result. The
template action then writes `str(value)`, so `{{ true }}\n` lands as `True`
(4 bytes), `{{ none }}\n` as an empty file, `{{ [1, 2] }}\n` as `[1, 2]`,
and only a string body keeps its newline (`{{ "x" }}\n` -> `x\n`). krikri
stringified the render and topped the newline back up for every shape.

**Fixture.** Bool, string, list, none, dict and int single-expression bodies,
plus a `{% set %}` and an `{% if %}` wrapping one value (Jinja's concat counts
emitted values, not template nodes, so both still return the native value),
with a slurp plus a `b64decode | to_json` debug so the exact destination bytes
are visible in the transcript. `expected.out` is real ansible-core 2.21.6.
