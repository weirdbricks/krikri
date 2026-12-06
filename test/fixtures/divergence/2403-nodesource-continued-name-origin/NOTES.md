# #2403 - transitiv.nodesource: backslash-continued module `name:` arg pins the fact read on the task's own name line

- Issue: https://github.com/weirdbricks/krikri/issues/2403
- Role: `transitiv.nodesource` (rocky, round round29942526)
- Class: output gap (INJECT_FACTS_AS_VARS warning origin; PLAY RECAP bytes)

**What diverged.** The role's `tasks/setup-RedHat.yml` "Install NodeSource repo
RPM" task reads `ansible_distribution_major_version` and
`ansible_userspace_architecture` inside a `yum: name:` argument written as a
double-quoted URL escaped across three lines (`.../el/\` newline
`{{ fact }}/...`). Real ansible tagged that INJECT_FACTS_AS_VARS deprecation at
the argument's own opening quote (`setup-RedHat.yml:11:11`); krikri tagged it at
the task's `- name:` value token (`setup-RedHat.yml:9:9`), so the Origin line,
the excerpt and the caret column all differed - the round's `PLAY RECAP bytes
differ (1367 B ansible, 1387 B krikri)` in both phases.

**Why.** `ResultDisplay.param_key_line_index` disambiguates the several `name:`
lines that qualify for one task - the task's own `- name:` opens the mapping,
the module's `name:` sits deeper in it - by matching each candidate line's
inline value against the text being rendered. A folded scalar (`name: "a` newline
`  b"`) is recognised because its first line is a prefix of the parsed value.
A `\`-escaped continuation breaks that: YAML joins the lines with NO space and
drops the escaping backslash, so the first line's text ends with a `\` the
parsed value never carries and the prefix check failed. With no candidate the
scan fell back to the first qualifying `name:` line, which is the task's own.

**Fix.** `scalar_continues?` drops a double-quoted scalar's trailing escape
backslash before the prefix comparison (a single-quoted or plain scalar takes
the backslash literally, so only the double-quoted form is affected).

**Corpus fit.** `playbook.yml` is the role's task with only what a localhost
capture needs adapted: `yum` cannot run on a non-RHEL capture host, so the
module is `ansible.builtin.set_fact` (it takes arbitrary argument keys, so the
`name:` argument - the line that reads the facts - stays verbatim, key and
`\`-continuation included) and the task's
`register`/`until`/`retries`/`delay`/`when` retry machinery is dropped (it
guarded the repo-file check, which the case does not need). The play defines the
role's own `nodesource_version` default.

    bin/krikri-capture-case test/fixtures/divergence/2403-nodesource-continued-name-origin

`expected.out` is real ansible-core 2.21.6's transcript (`Origin:
<WORK>/playbook.yml:18:15`, the `name:` value's opening quote). Before the fix
krikri printed `playbook.yml:16:13`, the task's `- name:` value.
