# #3237 - jagregory.sinopia: Gathering Facts died on a `.inf` role default

- Issue: https://github.com/weirdbricks/krikri/issues/3237
- Role: `jagregory.sinopia` (ubuntu, round `logs___1798014679`, round29966925)
- Class: behavioural bug (ansible gathered facts and ran the play, krikri failed the implicit Gathering Facts task and ran nothing)

**What diverged.** The role's `defaults/main.yml` sets

```
sinopia_max_users: .inf
```

PyYAML's float resolver spells infinity in dotted form, so `.inf` is a real
Python float infinity and ansible accepts it: `debug: var=sinopia_max_users`
prints `Infinity`, and `{{ sinopia_max_users }}` renders `inf`. Crystal's
JSON builder refuses non-finite floats (`Infinity not allowed in JSON`), and
the implicit Gathering Facts had to ship its whole variable context to the
facts plugin with a bare `config.to_json`. The whole gather died with:

```
TASK [Gathering Facts] *********************************************************
failed: [testhost]
  Error gathering facts: Infinity not allowed in JSON
```

against ansible's `ok: [testhost]`, so none of the role's tasks ran.

**Fixture.** The role's `defaults/main.yml` verbatim (no tasks: loading the
defaults is all the failing task did), plus one `debug: var` so the value's
type is visible in the transcript too. `gather_facts: true` keeps the failing
task itself in the case.

**Fix.** `Krikri.plugin_config_json` (`src/krikri/param_sentinels.cr`) is now
the one serializer every plugin config producer uses (gather, task dispatch,
async), encoding non-finite floats through the existing native-wire sentinel
instead of Crystal's strict JSON builder; plugins restore the sentinel at
their config boundary (`BasePlugin`, `FactsGatherer.run`).
