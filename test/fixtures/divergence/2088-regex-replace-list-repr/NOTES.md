# 2088 - regex filters stringify a list input as JSON, not Python's str()

- Issue: https://github.com/weirdbricks/krikri/issues/2088
- Role: caddy_ansible.caddy_ansible (ubuntu), round round29933994,
  `tasks/github-url.yml` "Show available Caddy releases"
- Evidence: `logs___1796038575/caddy_ansible_caddy_ansible/compare_cold.diff`

## What diverged

The role hands a whole list to `regex_replace`
(`caddy_releases_json | json_query('[].ref') | regex_replace('refs/tags/', '')`)
and then debug-prints the result. Ansible's regex filters convert their input
with `to_text(value, errors='surrogate_or_strict', nonstring='simplerepr')`
(`ansible/plugins/filter/core.py`), i.e. Python's `str()`: the list becomes
`['v0.10.0', 'v0.10.1', ...]`. krikri stringified containers with
`JSON::Any#to_json`, so the message read `["v0.10.0","v0.10.1",...]` (2177 B
real vs 2337 B krikri).

`regex_search`, `regex_findall` and `regex_escape` share that conversion, and
`regex_escape` had a second broken copy on the krikri-jinja side
(`value.to_s` rendered `[JSON::Any("a.b"), ...]`); all four now go through one
simplerepr stringification. `null` follows `to_text`'s `str(None)` too, so
`{{ none | regex_replace('o', '0') }}` is `N0ne`.

## Case

The role's own `Set variable with list of available releases` + `Show
available Caddy releases` tasks. `json_query` lives in community.general,
which this case's scratch `HOME` does not carry, so the chain uses
`map(attribute='ref') | list` - the same list the community filter would
produce, which is all `regex_replace` reads. `releases.txt`'s slurp/from_json
step is replaced by the parsed list directly for the same reason.

`expected.out` is `bin/krikri-capture-case`'s capture from ansible-core
2.21.6.
