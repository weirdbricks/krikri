# #2397 - a when: chain's index-0 miss on a skipped command's empty stdout_lines keeps the lazy list's wording

- Issue: https://github.com/weirdbricks/krikri/issues/2397
- Role: `simoncaron.traefik` (rocky host, round `logs___1796535595` / round29942278)
- Class: check-mode behavioural difference - the task ran on one side only

**What diverged.** Under `--check` the role's

```yaml
- name: Gather currently installed traefik version (if any)
  ansible.builtin.command: "{{ traefik_binary_install_dir }}/traefik version"
  changed_when: false
  register: __traefik_current_version_output
  when: __traefik_is_installed.stat.exists
```

is skipped, and its registered result still carries `stdout_lines: []` (the
`command` module reports the keys it would have filled). The next three tasks
gate on

```yaml
when: (not __traefik_is_installed.stat.exists) or (__traefik_current_version_output.stdout_lines[0].split(" ")[1] != traefik_version)
```

with `__traefik_is_installed.stat.exists` TRUE on the round host (a traefik
binary left behind by an earlier phase), so the right-hand clause is the one
that runs. Real ansible-core fails it:

```
[ERROR]: Task failed: A 'when' expression failed: Error while evaluating conditional: ansible._internal._templating._lazy_containers._AnsibleLazyTemplateList object has no element 0
```

krikri answered the condition TRUE and ran the task (`ok: [testhost]`), then
ran "Unpack binaries"/"Propagate binaries" and went on to fail much later at
"Generate config file" - a different failing task and a different recap
(ok=10 vs ok=7).

**Why.** The chain's `.split(" ")` step is a Python-style method call. The
engine hands the `[0]` miss on the empty list to a CHAINABLE Undefined, so the
method call is the first step that cannot consume it and raises "is not
callable" - not a bracket miss. `ExpressionEvaluator#evaluate_bracket_expr`
only propagated the engine's own `has no element` wording, so every other
failure fell back to `@lookup.indexed`, i.e. the lenient `"undefined"`
sentinel; the comparison then came out true. Real's lazy list raises on the
SUBSCRIPT itself, before any later step runs, so the miss keeps the wording
`bracket_index_failure_message` already owns (prior art: the same machinery
issues #515, #2221, #2320 route through).

**Fix.** `evaluate_bracket_expr` (src/krikri/variable_substitutor/
expression_evaluator.cr) now runs that shared probe before falling back, so a
chain whose index-0 miss a later method call trips over raises the lazy list's
own element message instead of degrading.

**Fixture.** The role's `tasks/main.yml` lines 52-85 verbatim (`Check if
traefik is installed`, `Gather currently installed traefik version (if any)`,
`Download binary to local folder`), run with `--check` (flags.txt) because the
empty `stdout_lines` only exists where the command task is skipped. The
adaptations, all inventory/host side: `become: true` and the tags are dropped
(the case runs as the invoking user), `opt/traefik/traefik` is a stub so the
stat reports an installed binary the way the round host did, and `proxy_env`
is the role's own empty default. The last task fails on its `when:` before
get_url is ever reached on either engine.
