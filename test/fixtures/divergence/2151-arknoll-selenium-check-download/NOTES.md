# #2151 - arknoll.selenium "Download Selenium" under --check

- Issue: https://github.com/weirdbricks/krikri/issues/2151
- Role: `arknoll.selenium` 2.2.2 (round `round29935290`, ubuntu)
- Class: check-mode behaviour (`--check`: ansible `ok`, krikri `changed`)

**What diverged.** In the round's `--check` phase, the role's
`Download Selenium` task (`get_url` of
`http://selenium-release.storage.googleapis.com/2.53/selenium-server-standalone-2.53.0.jar`
into `/opt/selenium`) reported `ok` under real ansible and `changed` under
krikri, and the recap read `ok=5 changed=0` against `ok=5 changed=1`.

**Why.** The check-mode half is a consequence of the real runs before it.
Google Cloud Storage answers that jar with the literal header
`Content-Encoding: None` - the stored content-encoding, and "None" is what
GCS prints when nothing is stored. urllib ignores a `Content-Encoding` it
does not know, so real ansible stored the jar (and, on the warm run and in
`--check`, sent `If-Modified-Since` and got a `304` -> `ok`). krikri's
`get_url` let Crystal's `HTTP::Client` negotiate and then validate
`Content-Encoding` itself: `HTTP.parse_headers_and_body` answers
`415 Unsupported Media Type` for any encoding it does not recognise, which
the client reports as an abandoned connection,
`Request failed: <urlopen error Unexpected end of http response>`. The round's
cold and warm krikri runs both died on that (see
`logs___1796114695/arknoll_selenium/cold_krikri.out` and `warm_krikri.out`),
so its host had no jar at all by the check phase and a missing dest is
`changed` under `--check` - where ansible's host had the jar, got the `304`
and reported `ok`.

The fix is urllib parity in the shared download helper: every request carries
`Accept-Encoding: identity` (what urllib's `putrequest` sends, and what stops
Crystal from judging the response's `Content-Encoding` at all), and a body is
inflated only when the response says `gzip`, gated by get_url's `decompress:`
- exactly urls.py's `GzipDecodedReader` rule, under which `None`, `deflate`,
`br` and every other value are stored verbatim.

**Fixture.** The role's `create directory` and `Download Selenium` tasks
verbatim, with the GCS host replaced by the case's own `mirror.py` (a
GCS-shaped loopback endpoint: the same `Content-Encoding: None`, the same 2016
`Last-Modified`, the same `If-Modified-Since`/`304` handling). The role's
download task appears twice - once with `check_mode: false`, standing in for
the cold/warm run that really fetched the jar, and once verbatim for the
`--check` run the round compared - so one `--check` pass reproduces the
round's `changed`-then-`ok` without depending on an earlier run's host state.
Before the fix krikri dies in the seeding task with the round's own
`Unexpected end of http response` message.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.

The play's closing `Stop the mirror` task (and the pid the mirror writes) is
there because the mirror used to outlive its own run by up to its `LIFETIME`:
replaying the corpus twice within two minutes made the second run `wait_for`
the first run's expiring listener and then download from a port that had just
gone quiet - `Request failed: <urlopen error [Errno 111] Connection refused>`,
a failure with nothing to do with either engine. A mirror that cannot bind
because another run still holds the port now waits for it for its own lifetime
instead of giving up after five seconds, and the pid is written before that
wait so the play always has something to kill.
