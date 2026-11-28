# #1987 - freedomofpress.riemann: embedded `{{ }}` in failed_when must render strictly

- Issue: https://github.com/weirdbricks/krikri/issues/1987
- Role: `freedomofpress.riemann` (round `logs___1795896306`, cold + warm)
- Class: output gap (error text, failed_when verdict)

**What diverged.** The role's checksum guard is

    failed_when: riemann_checksum_result.stdout !=
                 "{{ riemann_download_checksum_result.stat.md5 }}  {{ ...|basename }}"

and ansible-core 2.21's `stat` no longer returns an `md5` field. Real renders
the clause's embedded `{{ }}` span with its strict templar before evaluating
the expression, so the missing attribute fails the clause:
`A 'failed_when' expression failed: Error while evaluating conditional: object
of type 'dict' has no attribute 'md5'`. krikri rendered the clause leniently,
turning the miss into an empty string, so the comparison simply came out True -
`A 'failed_when' expression evaluated to 'True'.` - and the whole
`<<< caused by >>>` chain, the fatal dump's `failed_when_result` and the task
verdict differed.

**Fixture.** The role's `packages.yml` guard task verbatim. The tasks above it
(apt install, get_url downloads) need a real host and the network, so they are
replaced by local staging copies into `<playbook_dir>/scratch`; `defaults` is
the role's own file verbatim, with `riemann_download_directory` overridden to
the scratch tree by the play.
