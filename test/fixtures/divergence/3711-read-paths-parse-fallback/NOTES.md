# 3711 - expression_read_paths: broad typeless rescues swallow every exception

- Issue: https://github.com/weirdbricks/krikri/issues/3711
- Class: engine robustness (no playbook-level divergence)

## What diverged

None at runtime: the three bare `rescue` blocks in `ExpressionReadPaths`
swallowed every exception from the template/expression walkers as if the input
were unparseable. They are narrowed to `KrikriJinja::TemplateError` around the
parser call only, so walker bugs propagate.

## Case

The transcript pins real ansible-core 2.21.6's behavior for the reader's two
outcomes: a valid lazy-container subscript renders only its selected member
(leaving the failing sibling lookup unrun), and an unparseable filter chain
reports the parser error. `expected.out` is `bin/krikri-capture-case`'s
capture from ansible-core 2.21.6.
