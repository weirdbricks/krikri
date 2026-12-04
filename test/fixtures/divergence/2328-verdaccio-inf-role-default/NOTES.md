# #2328 - verdaccio.ansible_verdaccio: Gathering Facts died on a `+inf` default

- Issue: https://github.com/weirdbricks/krikri/issues/2328
- Role: `verdaccio.ansible_verdaccio` (ubuntu, round `logs___1796395931`, round29939940)
- Class: behavioural bug (ansible gathered facts and ran the play, krikri failed the implicit Gathering Facts task and ran nothing)

**What diverged.** The role's `defaults/main.yml` sets

```
verdaccio_auth:
  htpasswd:
    file: "{{ verdaccio_datadir }}/htpasswd"
    max_users: +inf
```

PyYAML's float resolver spells infinity and NaN only in dotted form
(`[-+]?\.(inf|Inf|INF)`, `\.(nan|NaN|NAN)`), so the bare `+inf` is the plain
string `"+inf"` to ansible - `debug: var=verdaccio_auth` prints
`"max_users": "+inf"`. Crystal's YAML core schema reached the same scalar
through the strtod-backed `String#to_f?`, which accepts `inf`/`infinity`/`nan`
without the dot, and resolved it to `Float64::INFINITY`. The play kept going
until the implicit Gathering Facts had to ship its variable context, and the
whole gather died with `Infinity not allowed in JSON` (Crystal's JSON builder
refuses non-finite floats):

```
TASK [Gathering Facts] *********************************************************
failed: [testhost]
  Error gathering facts: Infinity not allowed in JSON
```

against ansible's `ok: [testhost]` - the round's cold and warm diffs.

**Fixture.** The role's `defaults/main.yml` verbatim (`roles/
verdaccio.ansible_verdaccio/defaults/`, no tasks: loading the defaults is all
the failing task did), plus one `debug: var=verdaccio_auth` so the value's
type is visible in the transcript too. `gather_facts: true` keeps the failing
task itself in the case.

**Fix.** `Krikri::YAML::Schema::Core.parse_finite_float?`
(`src/krikri/yaml_bigint.cr`) - the one place krikri's core-schema override
falls back to `parse_float?` - now yields a string rather than a non-finite
float, so only the dotted spellings (which `parse_float_infinity_and_nan?`
handles first) are infinities/NaN, exactly like PyYAML. An overflowing
exponent (`1e400`, which PyYAML also keeps a string) is covered by the same
guard.
