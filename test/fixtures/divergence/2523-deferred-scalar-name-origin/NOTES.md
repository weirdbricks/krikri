# #2523 - koichirok.google_chrome: a name: argument opening below its key pins the task name

- Issue: https://github.com/weirdbricks/krikri/issues/2523
- Role: `koichirok.google_chrome` (rocky, round round29949132)
- Class: output gap (INJECT_FACTS_AS_VARS warning origin; PLAY RECAP bytes)

**What diverged.** The role's `tasks/RedHat.yml` "Ensure google-chrome package
is installed" task passes a `package: name:` argument written as a quoted
template that opens on the line BELOW the key and reads
`ansible_userspace_architecture` in its else branch. Real ansible pinned the
INJECT_FACTS_AS_VARS block at that scalar's own first line
(`RedHat.yml:12:7`); krikri pinned it at the task's `- name:` value token
(`RedHat.yml:9:9`), so the Origin line, the excerpt and the caret column all
differed - the round's `PLAY RECAP bytes differ (1194 B ansible, 1203 B
krikri)` in both phases.

**Why.** One task carries several qualifying `name:` lines - the task's own
`- name:` opens the mapping, the module's `name:` sits deeper in it - and
`ResultDisplay.param_key_line_index` tells them apart by matching each
candidate line's inline value against the text being rendered. A block
sequence, a scalar continued on the following lines and a block scalar were
recognised; a value that OPENS on the next line leaves only whitespace after
the colon, so no candidate matched and the scan fell back to the first
qualifying line, the task's own `name:`.

**Fix.** `param_key_line_index` recognises a key line whose value opens below
it as one quoted or plain scalar holding the rendered text, via the new
`deferred_scalar_holds?`, and pins the read on that first content line -
where real's value node starts.

**Corpus fit.** `playbook.yml` imports `roles/koichirok.google_chrome/tasks/
RedHat.yml`, which keeps the role's task YAML verbatim except for the module:
`package:` becomes `ansible.builtin.set_fact:` (it takes arbitrary argument
keys, so the `name:` argument - the scalar that reads the fact, opening quote
included - stays verbatim) because a capture host has no RHEL package
manager. The role's two values are inlined as play vars, and the role's
`import_tasks ... when: ansible_os_family == "RedHat"` guard is dropped so the
task runs on the capture host.

    bin/krikri-capture-case test/fixtures/divergence/2523-deferred-scalar-name-origin

`expected.out` is real ansible-core 2.21.6's transcript. Before the fix krikri
printed `<WORK>/roles/koichirok.google_chrome/tasks/RedHat.yml:9:9` (the task
name); real and the fixed engine print `...:12:7` (the scalar's first line).
