# #2428 - davidalger.repo_ius: block-scalar module param pins the fact read on the task's own name line

- Issue: https://github.com/weirdbricks/krikri/issues/2428
- Role: `davidalger.repo_ius` (rocky, round round29943937)
- Class: output gap (INJECT_FACTS_AS_VARS warning origin; PLAY RECAP bytes)

**What diverged.** The role's `tasks/main.yml` "Install IUS repo" task reads
`ansible_distribution_major_version` inside a `yum: name:` argument written as
a `|` block scalar (`name: |` with the RPM URL on the indented line below).
Real ansible tagged that INJECT_FACTS_AS_VARS deprecation at the argument's own
`|` indicator (`main.yml:10:11`); krikri tagged it at the task's `- name:`
value token (`main.yml:8:9`), so the Origin line, the excerpt and the caret
column all differed - the round's `PLAY RECAP bytes differ (710 B ansible, 727
B krikri)` in both phases.

**Why.** `ResultDisplay.param_key_line_index` disambiguates the several `name:`
lines that qualify for one task - the task's own `- name:` opens the mapping,
the module's `name:` sits deeper in it - by matching each candidate line's
inline value against the text being rendered. A block-sequence value and a
scalar continued on the following lines were both recognised, but a block
SCALAR's text sits on the indented lines BELOW its `key: |` header, so that
line's inline text is just the indicator: no candidate matched and the scan
fell back to the first qualifying `name:` line, the task's own.

**Fix.** `param_key_line_index` recognises a block-scalar header (`|`, `>`,
with chomping/indentation indicators) whose content below it is the value
being rendered, via the new `block_scalar_holds?`; the caret then lands on the
indicator itself, where real's value node starts.

**Corpus fit.** `playbook.yml` is the role's task with only what a localhost
capture needs adapted: `yum` cannot run on a non-RHEL capture host, so the
module is `ansible.builtin.set_fact` (it takes arbitrary argument keys, so the
`name:` argument - the block scalar that reads the fact, indicator included -
stays verbatim) and the task's `register`/`when` machinery is dropped.

    bin/krikri-capture-case test/fixtures/divergence/2428-davidalger-repo-ius-block-scalar-name-origin

`expected.out` is real ansible-core 2.21.6's transcript (`Origin:
<WORK>/playbook.yml:15:15`, the `|` indicator). Before the fix krikri printed
`playbook.yml:13:13`, the task's `- name:` value.
