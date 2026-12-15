# #2900 - a non-string `when:` value gets real's by-TYPE refusal

- Issue: https://github.com/weirdbricks/krikri/issues/2900
- Modules: `ansible.builtin.debug`
- Class: structured output (`[ERROR]` chain wording and Origin)

**What diverged.** Real validates the type of a conditional field before it
evaluates it: a non-string scalar or container is refused with
`Conditional expressions must be strings.` krikri kept the condition as a
`String?` (`when:`) or `Array(String)?` (`when:` list) from parse time, so the
YAML type was already gone - `when: 0` evaluated as the expression "0" and
failed with the strict non-boolean-result wording
(`Conditional result (False) was derived from value of type 'int' ...`), and
a mapping literal was read as a variable name (`'{"a" => 1}' is undefined`).

**Why.** The parse now records the clauses whose raw YAML value was neither
a string nor a bare boolean (`Task#non_string_when_clauses`), and the when:
evaluator raises real's by-type message for them before compiling anything.
A bare `when: true`/`when: false` still evaluates as the clause's own
boolean, and a variable holding an int keeps the non-boolean-result error -
both live-verified against ansible-core 2.21.6.

**Fixture.** The reporter's own playbook, adapted only to run against
localhost; `expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`.
