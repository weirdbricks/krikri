# jenstimmerman.vaultwarden: a regex pattern containing a double quote matched nothing

The role's `tasks/version.yml` derives the latest webvault version from the
upstream `DockerSettings.yaml` it just fetched:

```yaml
vaultwarden_webvault_remote_version: "{{ vaultwarden_webvault_remote_metadata.content |
regex_search('vault_version: [^\n]*') | regex_replace('.*\"([^\"]+)\".*', '\\1') }}"
```

and then debug-prints it. Real ansible prints `v2026.10.1`; krikri printed the
untouched `regex_search` result, `vault_version: "v2026.10.1"` - the
`regex_replace` never matched.

The filter is one of the Ansible filters the jinja engine delegates to this
repo's own JSON-level implementation: after resolving each argument the engine
re-serializes it with JSON's own escaping and hands
`regex_replace(".*\"([^\"]+)\".*", "\\1")` back to `FilterEngine#apply`. The
argument splitter tracked quotes but not backslash escapes, so the `\"` it saw
closed the literal early, the comma after it was swallowed into the pattern
(`"", "\1`), and no pattern matched anything.

Both quote-aware splitters now honour the in-literal escape (the same rule
Jinja and Python lex with), so an argument that merely contains a double quote
survives the round trip.

- issue: #2400
- role: jenstimmerman.vaultwarden (rocky, round 29942321)
- phase: cold + warm (block 11, task tasks/version.yml:38)
- divergence: ansible=`"msg": "v2026.10.1"` krikri=`"msg": "vault_version: \"v2026.10.1\""`

## Corpus fit

`playbook.yml` is the role's own "Set fact latest vaultwarden webvault release"
and "Print latest vaultwarden webvault release" tasks, verbatim, inside the
block's `when: not ansible_check_mode` gate. The block's two `uri:` tasks are
replaced by the `content` the second one registers as `vars:` - their HTTP
responses are input, and a corpus case never reaches the network. `expected.out`
was captured with `bin/krikri-capture-case` from real ansible-core 2.21.6.
