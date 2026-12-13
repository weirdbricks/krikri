# 2293 - ChristopherDavenport.openssl

Issue: https://github.com/weirdbricks/krikri/issues/2293
Role: `ChristopherDavenport.openssl` (rocky), round `logs___1796333957`

## What diverged

The role's `Check OpenSSL Install State` task registers a FAILED result, then
`Set Installed` computes its fact from that result:

    set_fact:
      __openssl_installed: "{% if __openssl_version|failed%}false{% elif ... %}"

`failed` is a TEST in ansible-core's Jinja environment, never a filter, so both
engines fail the task. Real 2.21.6 fails it while RESOLVING the set_fact value
and reports the whole finalization chain:

    Task failed: Finalization of task args for 'ansible.builtin.set_fact'
    failed: Error while resolving value for '__openssl_installed': Error
    rendering template: No filter named 'failed' found.

krikri printed the bare engine error instead - `Task failed: line 1: unknown
filter "failed"`, with no Finalization/`Error while resolving value` stanzas
and no Origin block for the value.

## Cause

A filter name in an `{% if %}` condition sits in a Jinja SOFT frame, so real
only resolves it when the frame runs and words it as a RENDER failure
(`Error rendering template: ... found.`); a name in any other construct is
resolved while compiling the template and fails
`Syntax error in template: No filter named 'x'.` (live-verified vs 2.21.6 for
both shapes, and for the `{{ }}` / `{% for %}` forms too).

Both shapes are one bug in krikri: `JinjaRenderer#render` already turned an
unknown filter name into `FilterEngine::UnknownFilterError` (which the arg
finalization chain wraps), but set_fact renders through
`#render_capturing_chunks!` because it wants the native chunk types, and that
path let krikri-jinja's own `TemplateError` escape unwrapped. Neither path
consulted the frame either, so the soft-frame case would have been worded as a
compile-time syntax error. Both now share one `retry_unknown_feature!` that
keeps the one-chance role-local plugin retry and raises real's wording for the
frame the name sits in.

## Fixture

`playbook.yml` copies the role's two tasks verbatim (`tasks/main.yml:9-27`)
with the `defaults/main.yml` values they read (`openssl_install_location`,
`openssl_version`) as play vars. The role's earlier package-install task is
dropped: it only decides whether the check succeeds, which the divergence does
not depend on - the check fails either way, and its `ignore_errors` keeps the
run going to the failing `Set Installed`.
