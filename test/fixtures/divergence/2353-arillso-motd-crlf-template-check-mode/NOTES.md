# #2353 - arillso.motd: the check run's motd template task

- Issue: https://github.com/weirdbricks/krikri/issues/2353
- Role: `arillso.motd` (round `logs___1796434681`, check phase, ubuntu)
- Class: check-mode behavioural bug - one item's result and the PLAY RECAP's
  `changed` counter differ (ansible `changed`/1, krikri `ok`/0)

**What diverged.** `Ubuntu : configure motd` templates eleven scripts into
`/etc/update-motd.d/`. Six of them (`90-updates-available`,
`91-release-upgrade`, `95-hwe-eol`, `97-overlayroot`, `98-fsck-at-reboot`,
`98-reboot-required`) are stock distro scripts with CRLF line endings and no
Jinja syntax at all. Real ansible never compiles such a source - its
templating engine's `is_possibly_template` gate hands the string back
object-for-object - so Jinja's CRLF-to-LF lexer normalization never touches
it and the file lands CRLF, which is what the round's converged host held.
krikri rendered every source through its Jinja engine regardless: its own LF
render differed from the converged CRLF dest, so the check re-run reported
`changed` for those six items where ansible reported `ok` - in this case's
own replay, `changed=2` against the recorded `changed=1` (only the seed task
changes):

    TASK [Ubuntu : configure motd] ***
    -ok: [localhost] => (item=90-updates-available)
    +changed: [localhost] => (item=90-updates-available)
    ... (five more)

`02-facts.j2` and `03-sysinfo.j2` also carry CRLF but do hold `{{ }}`/`{% %}`
markers, so ansible does compile them - and there Jinja's normalization is the
observed behavior, rendering them LF. They are not part of this case: the
`03-sysinfo` item the round singled out is re-rendered from gathered facts
(its interface list order is the host's raw readdir order in both engines),
so it cannot be pinned in-process.

**Fixture.** The seed task writes each script exactly as a real run leaves it
(`check_mode: false`, inside the scratch tree) and the role's own task follows
verbatim; only `src:`/`dest:` are pointed at the scratch tree via
`playbook_dir`, and `owner:`/`group:` are dropped because the spec process is
not root. `expected.out` was captured from pinned real ansible-core 2.21.6
with `bin/krikri-capture-case` (the case needs nothing from a host beyond a
local python, so it replays in-process). The same two failures are pinned
directly by `test/integration/template_no_marker_source_bytes_test.cr`, which
asserts both the written bytes and the `--check` verdict.
