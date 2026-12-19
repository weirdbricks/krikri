# 3084 - community.general.xml: namespaces argument silently dropped

- Issue: https://github.com/weirdbricks/krikri/issues/3084
- Role: buluma.jira (ubuntu), round 29961102 (related #3080)
- Class: tier 1 behavioural (task failed instead of patching)

## What diverged

The task passes a namespaced xpath with a `namespaces:` mapping. Real
ansible-core 2.21.6 + community.general 12.5.0 resolves `ns:` and creates
`<session-config><session-timeout>30</session-timeout></session-config>`
(`changed: [localhost]`). krikri left `@namespaces` empty, so the xpath
matched nothing and auto-creation failed with `Can't process Xpath  in order
to spawn nodes!` (rc=2).

## Why

The parser marks a literal mapping argument with `NON_STRING_PARAM_PREFIX`
(and the executor does the same for a whole-span `{{ dict_var }}` container).
`plugins/xml.cr`'s `namespaces_from` reads `@config["params"]` raw, so it saw
the marker-prefixed string and its one `JSON.parse` failed; the marker was
only demoted into `@params`. Decoding the marker (and the double-quoted JSON
string wire form) restores the namespace map.

## Fixture

`expected.out` is `bin/krikri-capture-case`'s capture from ansible-core
2.21.6. The playbook is the issue's repro with `path:` pointed at the case's
own `web.xml` so the run stays inside the scratch directory.
