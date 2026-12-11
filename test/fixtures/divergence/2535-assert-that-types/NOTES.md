# #2535 - assert: that: item types, msg alias and message validation

- Issue: https://github.com/weirdbricks/krikri/issues/2535
- Class: output gap (wrong/missing wording for several
  `ansible.builtin.assert` shapes)

**What diverged.** Live probes against ansible-core 2.21.6 showed krikri
differing from real assert on: a missing `that:` ("missing required
argument:" singular vs real's "missing required arguments: that"), a
non-string `that:` item (`[123]`, `[1.5]`, `[[1]]`, `[{a: 1}]` - real fails
"Conditional expressions must be strings." while krikri stringified the
item and evaluated it), an empty/null item (real's broken-conditional
wording + hint, krikri's empty-operand undefined reference), a bare YAML
bool item (real reports `assertion: false` as a bool; krikri reported the
string "False"), the `msg` alias vs `fail_msg:` precedence (real folds the
alias into fail_msg, alias wins; krikri preferred fail_msg), a
dict/null/non-string-list `fail_msg:`/`success_msg:` (real's
str_or_list_of_str wrapped TypeError before any condition runs; krikri
ran the assert with the value stringified), an unparseable `that:` item
(`x ==`, `(x == 5`, `# comment`, adjacent operands - real's "Syntax error
in expression: ..." wording; krikri reported an undefined reference), a
whole-template `that: "{{ mylist }}"` (real resolves it to the list
before validation; krikri failed it as a non-bool list - covered by a
plain regression spec instead of this case, because this transcript's
stderr also carries real's whole-template deprecation RECORD on the
registered result, a pre-existing gap outside assert's own logic), and an empty
`fail_msg:` (`""`/`[]` - real's registered msg is refilled to "Task
failed: Action failed: Unknown error.").

**Fixture.** Minimal in-process repro of the shapes above against
localhost; every task registers and dumps its result so the transcript
pins both the [ERROR] chain and the registered shape. `expected.out` was
captured from real ansible-core 2.21.6 via `bin/krikri-capture-case`.
