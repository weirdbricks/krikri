# #3032 - webarchitect609.skype: apt_key leaks curl's TLS handshake error

- Issue: https://github.com/weirdbricks/krikri/issues/3032
- Role: `webarchitect609.skype` (ubuntu), round `logs___1797602805`
- Class: output gap (failure result `msg`)

**What diverged.** The role's `Add GPG key.` task fetches
`https://repo.skype.com/data/SKYPE-GPG-KEY`. The peer resets the TLS
handshake, so real ansible's `fetch_url` catches urllib's URLError and fails
`Failed to download key at <url>: Request failed: <urlopen error [Errno 104]
Connection reset by peer>`. krikri's `apt_key` shells out to curl, whose
exit 35 (TLS connect error) had no branch and fell through to the unknown
error catch-all, leaking `An unknown error occurred: curl: (35) Recv
failure: Connection reset by peer`.

**Why.** Curl exit 35 is a connection error/SSLError at the urllib layer,
so `fetch_url` words it through its URLError branch. The exact reason can be
an errno (`[Errno 104] Connection reset by peer`) or a Python build's
`_ssl.c` line (for a handshake EOF), so the failed fetch is re-run under the
target's own Python and its `str()` is used verbatim. `FetchUrlFailure` now
owns that probe and wording for both key fetchers.

**Fixture.** The role's task, with the public URL pointed at loopback port 1
(refused instantly) and a `bin/curl` double exiting 35 like the peers that
reset the round's TLS handshake; the case still exercises the exit-35 branch
and checks krikri reports urllib's `Request failed: <urlopen error ...>`
wording instead of curl's stderr. `bin/apt-key` and `bin/gpg` doubles let
`find_needed_binaries` pass without touching the host keyring.
`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.
