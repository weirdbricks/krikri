# #2209 - samdoran.caddy: "reload caddy" handler ran in check mode where real skips it

- Issue: https://github.com/weirdbricks/krikri/issues/2209
- Role: `samdoran.caddy` (rocky, round29936662)
- Class: behaviour under `--check` (a `when:` on a registered result's filter chain)

**What diverged.** Under `--check`, real ansible printed
`skipping: [testhost]` for the handler and krikri printed
`changed: [testhost]`, so the recap read
`ok=8 changed=3 skipped=3` (ansible) against
`ok=9 changed=4 skipped=2` (krikri).

**Why.** The role's `handlers/main.yml` gates the handler on

```yaml
when: service_start | default({}) is not changed
```

with `service_start` registered from "Start and enable Caddy", which
reports `changed: true` in check mode. Ansible evaluates the filter chain
and applies the `changed` test to its VALUE, so `is not changed` is false
and the handler is skipped.

krikri's `ConditionalEvaluator` handled `is changed`/`is not changed` by
reading the operand back as a variable NAME (`result_field`), so the
literal text `service_start | default({})` was looked up in the variable
map, missed, and answered `false` - making `is not changed` true on a
genuinely changed result and running the handler. `default({})` in that
expression is what makes the failure silent: it exists exactly because
the registering task can be skipped, and that "empty mapping is not
changed" path swallowed the real value too.

**Fixture.** The role's own handler name, notification and `when:`
verbatim, with the registering `service:` task replaced by a `file:` on a
throwaway directory (`--check` reports it changed like the real service
task did on the round host - a case may not touch host state) and the
handler body a `debug:`, so the only difference left to compare is
whether the handler runs. `flags.txt` pins `--check`.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.
