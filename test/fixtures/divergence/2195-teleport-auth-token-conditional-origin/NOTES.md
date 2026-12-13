# #2195 - a value parsed at runtime keeps its position INSIDE the parsed document

- Issue: https://github.com/weirdbricks/krikri/issues/2195
- Role: `mdsketch.teleport` v2.0.0 (ubuntu), round `logs___1796178003`,
  class `set-fact-teleport-auth-token-from-precedent-configuration|warm|changed`
- Class: output gap - the strict-conditional error block names a different
  origin. Exit code, task list and the fatal line's wording are otherwise
  identical.

**What diverged.** The role's "Set fact teleport_auth_token from precedent
configuration" task, verbatim:

```yaml
- name: "Set fact teleport_auth_token from precedent configuration" # noqa no-handler
  ansible.builtin.set_fact:
    teleport_auth_token: "{{ old_conf.teleport.auth_token }}"
  when:
    - old_conf.teleport.auth_token is defined
    - old_conf.teleport.auth_token | string
    - not teleport_auth_token | string
```

`old_conf` comes from the role's own `slurp: src=/etc/teleport.yaml` piped
through `b64decode | from_yaml`, so the second `when:` clause tests a str a
runtime YAML parse produced. Real printed

```
Conditional result (False) was derived from value of type 'str' at '<unknown>:4:15'. Conditionals must have a boolean result.
```

where krikri printed the `when:` token's own position
(`roles/mdsketch.teleport/tasks/auth_conf.yml:17:7`).

**Why krikri had it wrong.** ansible-core tags every node a YAML parse builds
with the position of that node inside the parsed text, and `from_yaml` parses
a STRING rather than a file - so the tag has no path to name and its Origin
prints as `<unknown>:<line>:<column>`. The tag is carried on the value object
itself, which is why a filter that hands its argument through (`default`,
`mandatory`, and `string` over a value that already is a str) keeps it while a
filter that builds a new value (`trim`, `string` over a dict) drops it.
krikri tracked no origin at all for a runtime parse, so every such conditional
fell through to the when-token labelling.

**Fix.** `decorate_conditional_value_origin` gained a `parsed_document_origin`
branch: for an operand that is a base variable plus a `.key`/`['key']` path
(with or without a filter chain), when the tested leaf came from a set_fact
written as a single `{{ ... | from_yaml }}` span, the branch re-reads that
write's input half to recover the parsed text and reports the node's own
line/column from `YamlSourceMap` - the marks are libyaml's, so they are the
same numbers real prints. Filters in front of the parse that are not
pass-throughs, and a parse whose text cannot be recovered without re-running a
call, keep the old when-token answer rather than guessing.

Live-verified against ansible-core 2.21.6 for the node shapes this covers: a
whole parsed document at its root mapping (`<unknown>:2:1`), a dotted or
subscripted mapping (`<unknown>:4:3`), a flow sequence (`<unknown>:16:19`), a
scalar's value token (`<unknown>:4:15`), and the `default(...)`/`string`-over-a-str
pass-throughs; and that `| trim` and `| string` over a container still name the
`when:` token.

**Fixture.** The role's own `tasks/auth_conf.yml`, entered the way the role
enters it (its `main.yml` includes the file once a teleport configuration
already exists) with the two `become: yes` keywords dropped so the case can
read its own config without root. `teleport.yaml` is the role's
`default_teleport.yaml.j2` rendering for a fresh install - the document the
host's `/etc/teleport.yaml` holds on the round's warm phase, whose `auth_token`
value sits at line 4 column 15. `expected.out` was captured with
`bin/krikri-capture-case` from real ansible-core 2.21.6.
