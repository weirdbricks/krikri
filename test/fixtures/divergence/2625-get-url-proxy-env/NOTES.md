# #2625 - get_url ignores the task's proxy environment

- Issue: https://github.com/weirdbricks/krikri/issues/2625
- Class: `kpg:get_url` review; found by an A/B sweep against real
  ansible-core 2.21.6, not by a stats row.
- Task: `ansible.builtin.get_url` under
  `environment: {http_proxy: ..., https_proxy: ...}`

**What diverged.** With the task's `http_proxy` pointing at a closed port,
real ansible's request went through that proxy and failed
(`Request failed: <urlopen error [Errno 111] Connection refused>`); krikri
fetched the origin directly and reported `changed`. The reverse direction is
what this case pins: an origin host that only the proxy can answer.

fetch_url runs under urllib's default ProxyHandler, which routes each request
through the `http_proxy`/`https_proxy` variables of the MODULE process - which
Ansible populates from the task's `environment:` - with `no_proxy` exempting
hosts and `use_proxy: false` replacing the handler with a no-proxy one.
krikri's download helper already models all of that, but `get_url` passed none
of the three values on, so every get_url request went direct no matter what the
task environment (or the target's own environment) said.

The fix hands the helper the values out of the task's environment overlay (the
task's own environment wins over the target's, both spellings of each name
count) and leaves all three unset under `use_proxy: false`.

## Corpus fit

A forward proxy is the only way to observe this without a working origin: the
case's URL is `http://kpg-proxy-origin.invalid/src.txt`, which never resolves,
and `forward_proxy.py` - the case's own loopback stand-in, started by the play
and killed at its end - answers every proxied request (an absolute-URI target)
with a fixed body. So the proxied download can only succeed by actually going
through the proxy. Both tasks report only status_code/changed, and the second
(force) run pins the converged `changed: false` over the same path.

Local note: the case leaves no listener behind, and bind_within waits out a
previous replay's still-listening proxy on the same port.
