# #2788 - debug `var:` undefined leaves do not become inline error markers

- Issue: https://github.com/weirdbricks/krikri/issues/2788

**What diverged.** real debug evaluates `var:` under ansible's replacing
marker behavior: every undefined leaf becomes `<< error N - ... >>` with
the `[WARNING]: Encountered N template error(s).` block naming that
leaf's Origin, and containers keep their shape. krikri rendered a
looked-up value's container leaves as the literal text `undefined` with
no warning, and flattened a structured expression (`[a]`) to one bare
marker string.

**Fixture.** Play one is the issue's lazy containers (a dict leaf and a
list leaf read from one undefined name). Play two is `var: "[a]"`, whose
result real keeps as a one-element list holding the marker.
`expected.out` is real ansible-core 2.21.6.
