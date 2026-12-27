# #3598 - debug `var:` filter over a list holding an undefined element fails

- Issue: https://github.com/weirdbricks/krikri/issues/3598
- Task: `debug: var:` applying a filter to a container whose leaf template
  bottoms out at an undefined name
- Class: tier 1 behaviour (a task real succeeds on failed fatally)

**What diverged.** ansible's debug action evaluates `var:` as a Jinja
expression under a `RoutingMarkerBehavior` that routes every
`UndefinedMarker` to `ReplacingMarkerBehavior`: an untouchable undefined in
a container becomes an inline `<< error N - ... >>` leaf with the
`[WARNING]: Encountered N template errors.` block, while a filter that
CONSUMES the marker trips it and replaces the whole expression with the
single marker. krikri eagerly rendered the list's leaf templates during
scope preparation (and its stringifying-filter guard raised
`UndefinedVariableError`), failing the task for `l | string`,
`l | replace(...)`, `l | upper`, `l | join(...)`, `l | first`, `l | to_json`,
`'abc' | replace('b', l)` and `l | length`.

**Fixture.** Plays cover the issue's filter expressions, multiple errors and
nested containers, a variable defined through another variable, direct
undefined names/filter chains, attribute/subscript misses, fatal expression
failures (`ignore_errors`), `debug: msg:` remaining fatal, plus loop,
register and verbosity. `expected.out` is real ansible-core 2.21.6.
