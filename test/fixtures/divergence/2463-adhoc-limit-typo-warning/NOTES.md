# 2463 - ad-hoc `--limit` token matching no host was dropped silently

https://github.com/weirdbricks/krikri/issues/2463

The issue's repro is an AD-HOC invocation: `krikri all -i inv -m ping --limit
'alpha:typo:beta'` ran alpha and beta with rc 0 and no warning, while real
`ansible all -i inv -m ping --limit 'alpha:typo:beta'` prints
`[WARNING]: Could not match supplied host pattern, ignoring: typo` first
(live-verified vs ansible-core 2.21.6). The playbook CLI already warned
(its `limit_host_names`), so the gap was the ad-hoc CLI's limit block, which
applied the subset without validating its tokens.

The corpus replays `krikri-playbook` transcripts only - it cannot drive the
`bin/krikri` ad-hoc binary - so this case pins the issue's own scenario
through the playbook surface, which after the fix runs the SAME shared
`Krikri::HostPatternMatch.unmatched_terms` validator the ad-hoc CLI now uses.
The ad-hoc half of the fix is pinned by
`test/integration/adhoc_cli_test.cr`'s "warns for --limit tokens that match
no inventory host" regression, which asserts the exact warning text real
prints.
