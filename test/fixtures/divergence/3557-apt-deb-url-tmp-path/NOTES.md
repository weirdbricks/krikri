# #3557 - kurron.plex: failed URL deb install quotes the staging path

- Issue: https://github.com/weirdbricks/krikri/issues/3557
- Role: `kurron.plex` (ubuntu), split off #3546 after its fix verified
- Class: output gap (the dpkg failure message names different paths)

**What diverged.** The role's "Install Plex" task installs a `.deb`
from a URL; its postinst fails, so both engines report
`dpkg --force-confdef --force-confold -i <path> failed`. Real ansible
stages the download with `fetch_file` under its module tmpdir
(`~/.ansible/tmp/ansible-tmp-<time>-<pid>-<rand48>/<stem><rand8>.deb`),
which krikri-role-tester's masks reduce to `<TMP>`. Krikri staged the
same download in `Dir.tempdir`, leaking a `/tmp/...` path no mask
covered - the one remaining line of an otherwise identical round.

**Why.** `PluginHelpers::FetchTempfile.create` had no directory
parameter and always staged in `Dir.tempdir`, even though ansible's
`fetch_file` uses `dir=module.tmpdir`. The apt `deb:` and dnf
remote-rpm staging now create the file inside an ansible-tmp module
tmpdir (`FetchTempfile.module_tmpdir`, name shape shared with
`ScriptRemoteStaging`), and remove that directory with the staged
file. `DivergenceTranscript` gained the matching normalization: the
8 random characters of a fetch_file name inside a module tmpdir
collapse to `<RND>`; a local `deb:` path the role names itself (no
module tmpdir above it) still compares byte for byte.

**Fixture.** The URL `deb:` install (over `file://`, which
`fetch_file` serves exactly like http) against a minimal `.deb` whose
`dpkg -i` is failed by the shipped `bin/dpkg` shim, so no host state
mutates. The empty shipped status DB keeps both engines on the
install path. `expected.out` was captured with
`bin/krikri-capture-case` from ansible-core 2.21.6. Split off #3546:
that fix (half-configured skip) verified, but this staging-path leak
remained on main without it.
