# #3219 - appsilon.rstudio_connect: apt deb install rejects odd-padded ar member

- Issue: https://github.com/weirdbricks/krikri/issues/3219
- Role: `appsilon.rstudio_connect` (ubuntu), round `round29966271`
- Class: behavioural bug (task failed where ansible installed the package)

**What diverged.** The role downloads the RStudio Connect `.deb` and installs
it with `apt: {deb: ...}`. Real ansible installed it (`changed` cold, `ok`
warm); krikri failed the task with
`Module failed: Unable to install package: E:Invalid archive member header`.

**Why.** Debian packages are `ar` archives, and the `ar` format pads each
member's data to an even byte boundary with one newline byte. apt's archive
reader skips that pad byte. `deb_archive_error` computed the next header
offset as header (60) plus member size without the pad, so any odd-sized
member (compressed `control.tar.gz`/`data.tar.gz` members routinely are)
desynchronized the next 60-byte header read and reported a valid deb as
invalid. The offset now advances by one extra byte when the member size is
odd.

**Fixture.** The failing apt install of a `.deb` with an odd-sized
`control.tar.gz` member (built in the scratch tree by `build_odd_deb.py`),
with `bin/dpkg`/`bin/dpkg-query` doubles so nothing mutates the host.
`expected.out` was captured with `bin/krikri-capture-case` from ansible-core
2.21.6.
