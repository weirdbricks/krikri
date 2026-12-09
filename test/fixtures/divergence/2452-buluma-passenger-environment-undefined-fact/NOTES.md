# 2452 - buluma.passenger: environment: value with an undefined name still warns for its fact read

- Issue: https://github.com/weirdbricks/krikri/issues/2452
- Role: `buluma.passenger` (rocky), round `round29944940`
- Evidence: `logs___1796695281/buluma_passenger/compare_cold.diff`

## What diverged

The role's first task sets a three-entry `environment:` whose `PATH` names
an undefined `rbenv_plugins` and then, past it, reads the
`ansible_env.PATH` fact:

```yaml
environment:
  PATH: '{{ rbenv_root }}/bin:{{ rbenv_root }}/shims:{{ rbenv_plugins }}/ruby-build/bin:{{ ansible_env.PATH }}'
```

Two shapes differed:

- the failed keyword's Origin-less segment body printed the role's whole
  environment value, where real truncates it with textwrap.shorten
  (`width=120`, `' [...]'` placeholder): `.../bin:{{ [...]`.
- real printed the INJECT_FACTS_AS_VARS block for `ansible_env` even though
  the render dies on `rbenv_plugins` first. jinja2 hoists one `resolve()`
  per name a template's root frame loads above every output node, so the
  whole template's names are resolved before the undefined one raises -
  krikri substituted span by span and raised before the trailing read ever
  happened, printing nothing.

The truncation now lives in one place, `ResultDisplay.shorten_event_source`
(the failed-args block and the from_yaml non-string deprecation route
through it too), and the reads of an aborted render are replayed from the
parsed template by `VarSubstitutor.emit_aborted_template_fact_reads` - the
same root-frame walk a live jinja render uses.

## Case

`playbook.yml` is the role's verbatim `Install ruby 2.3.1` task (its own
`vars:`, `args: creates:` and `environment:`), adapted only to run against
localhost. It fails while templating the `environment:` keyword, so the
`command` never runs. `expected.out` is `bin/krikri-capture-case`'s capture
from ansible-core 2.21.6: the keyword chain with the truncated value
(`.../bin:{{ [...]`) followed by the `ansible_env` deprecation block.
