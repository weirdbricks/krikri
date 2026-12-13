# Issue #2439 - hampusstrom.headscale's version-test set_fact reports the engine's wording

- Issue: https://github.com/weirdbricks/krikri/issues/2439
- Role: `hampusstrom.headscale` (ubuntu host, round `round29944326`)
- Class: output gap (the task fails on both engines, the error text differs)

**What diverged.** The role's "Set headscale_upgrade_required=true (headscale
installed)." task is a `set_fact` whose value is a `{% if %}` block tag running
the `version` test:

    headscale_upgrade_required: "{% if headscale_installed_version is version(headscale_version, 'lt') %}true{% elif ... %}"

`headscale_installed_version` comes from `headscale version`'s raw stdout, which
upstream prints as `headscale version <tag>` plus commit/build lines, so
LooseVersion compares a `str` ("headscale") against an `int` ("0") and the test
raises. Real ansible-core 2.21.6 fails the task through the task-arg
finalization chain - four stanzas, the innermost being the bare
`Version comparison failed: ...` with no Origin. krikri printed the Jinja
engine's own wrapper instead (`Task failed: line 0: The test plugin
'ansible.builtin.version' failed: ...`), with only the task-level Origin block.

The root cause was that a `{% %}` block-tag argument rendered by krikri-jinja
re-raises a failing test plugin as the engine's runtime `TemplateError`, which
the arg-finalization ladder treated as opaque and re-raised, so the test
plugin's own wording never reached the finalization chain (`{{ }}` test
failures already did, via the typed `TestPluginError` arm).

**Fixture.** The failing task from `tasks/version-check.yml` (lines 59-61)
verbatim, with the two variables it consumes pinned to the values the round's
earlier stat/command tasks produced (a real `headscale version` transcript and
a release tag with its `v` stripped). Those earlier tasks need a real host and
the GitHub API and never get this far, so they are not shipped.
