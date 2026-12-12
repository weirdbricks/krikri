# #2666 - get_url resolves a scheme-less proxy as an opaque URI

- Issue: https://github.com/weirdbricks/krikri/issues/2666
- Task: `ansible.builtin.get_url` under
  `environment: {http_proxy: "127.0.0.1:18499"}`

**What diverged.** urllib's `_parse_proxy` reads a proxy value with no
scheme as an authority (host:port), so the request connects to
127.0.0.1:18499 and fails refused. Krikri's `URI.parse` read the same
string as scheme `127.0.0.1` with no host, and the connect resolved the
empty host (`[Errno -5] No address associated with hostname`) - the
issue's original `-2 vs -5` report was the same root cause with an
unresolvable authority name.

The closed port keeps the case offline and the refusal instant, so
`elapsed` is 0 on both engines; the slow-DNS variant is pinned by an
integration test assertion instead (see the playbook header).
