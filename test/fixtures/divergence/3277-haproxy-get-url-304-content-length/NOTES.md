# #3277 - andrewrothstein.haproxy "download..." diverges on warm run

- Issue: https://github.com/weirdbricks/krikri/issues/3277
- Role: `andrewrothstein.haproxy` (round `round29967685`, ubuntu)
- Class: behavioural bug - a task ran on one side only (warm download failed
  in krikri, was ok in ansible)

**What diverged.** On the warm run, the role's `download...` task re-fetches
`https://www.haproxy.org/download/1.7/src/haproxy-1.7.1.tar.gz` into an
existing `/tmp/haproxy-1.7.1.tar.gz`. Real ansible reports `ok` (conditional
GET answered 304 Not Modified), krikri failed with
`Request failed: <urlopen error Status 304 should not have a body>`.

**Why.** www.haproxy.org answers the 304 with the resource's own
`Content-Length: 1730401`. Python's urllib (`http.client`) ignores
Content-Length on 304/204/1xx because those statuses never carry a body.
Crystal's `HTTP::Client::Response.from_io?` picks `BodyType::Mandatory` for
statuses that allow a body but leaves every other status on
`BodyType::OnDemand`; OnDemand still honors Content-Length, builds a
`FixedLengthContent`, and `Response#initialize` then raises
`ArgumentError("Status 304 should not have a body")`. The shared response
parser (`PluginHelpers::HttpResponseCompat`, used through `HTTP::Client#exec_compat`
by both the shared `HTTPDownload` helper and `uri`) now parses non-mandatory
statuses as `BodyType::Prohibited`, matching `http.client`, so `get_url`
reaches its existing 304 not-modified branch and reports `ok`.

**Fixture.** The role's `download...` task runs twice against the case's own
`mirror.py` (a haproxy.org-shaped loopback endpoint: the first GET serves
the archive, a conditional GET answers 304 with a non-zero Content-Length).
The role's task is verbatim apart from localhost adaptation (`become` dropped,
dest under `playbook_dir`, URL pointed at the loopback mirror). Before the
fix the second task fails with the round's `Status 304 should not have a body`
message; after it both runs report `ok` (the second `changed: false`).

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.
