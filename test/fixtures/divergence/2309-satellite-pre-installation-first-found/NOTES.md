# #2309 - miteshget.satellite_installation: a lookup term's nested leaf is templated

- Issue: https://github.com/weirdbricks/krikri/issues/2309
- Role: `miteshget.satellite_installation` (round `round29939369`, cold + warm)
- Class: behavioural bug - the task failed in real ansible and succeeded in krikri

**What diverged.** The role's `tasks/main.yml` runs

```yaml
- name: Satellite Pre-installation tasks file only first match
  include_tasks: "{{ item }}"
  loop: "{{ query( 'first_found', satellite_pre_installation_task_files | d('/no/file/provided') , errors='ignore') }}"
```

and its `defaults/main.yml` lists

```yaml
satellite_pre_installation_task_files:
  - ../../satellite_pre_installation.yml
  - ../configs/{{ env_type }}/satellite_pre_installation.yml
```

with `env_type` set nowhere. Real fails the task with
`[ERROR]: Task failed: 'env_type' is undefined` (exit 2, `failed=1`); krikri
skipped every include and reported `ok=4 changed=3 failed=0 skipped=3`
(exit 0).

**Why krikri had it wrong.** ansible-core templates every `lookup()`/`query()`
TERM *recursively* before the plugin runs (`listify_lookup_plugin_terms` ->
`templar.template`), so the container's nested `{{ env_type }}` leaf is
rendered as part of the task's own templating and its undefined read is fatal -
the lookup's `errors='ignore'` option never sees it, because the plugin never
runs. Both krikri evaluators handed first_found the still-raw leaf: the
candidate then missed, first_found reported no match, and `errors='ignore'`
turned that miss into an empty list, so the loop had zero items.

**Fix.** `Krikri::LookupTerms` (src/krikri/lookups/lookup_terms.cr) is now the
one recursive walk a lookup term takes: strings carrying Jinja markers are
rendered, containers are walked leaf by leaf, and host-derived (`!unsafe`,
registered-result) text stays verbatim. Both lookup routes route their terms
through it - the krikri-jinja engine's `prepare_lookup_terms` (whole-span
`{{ query(...) }}`, which this case's loop takes) and the hand-rolled
dispatch's `evaluate_lookup_term`/`first_found_params`.

**Fixture.** The failing task and the role defaults entry it reads are copied
verbatim from the role; the firewalld import above it and the include_tasks
after it are dropped (the lookup is what diverges, and those need a real
Satellite host). `expected.out` was captured with `bin/krikri-capture-case`
from real ansible-core 2.21.6; the task fails before any include runs, so no
root access or package install is needed.
