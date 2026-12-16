# #2592 - nsupdate argspec conversion wording and dnspython crash shapes

- Issue: https://github.com/weirdbricks/krikri/issues/2592
- Class: output gap (argument validation / uncaught-exception shapes)

**What diverged.** community.general.nsupdate's failures that never
reach a DNS server were spelled wrong in several places: a float
port string (53.5) reported the old "<class 'str'>" conversion
wording instead of parameters.py's quoted-repr form; an
out-of-range port (70000/-1) reported a socket error instead of
dnspython's uncaught `connect_ex(): port must be 0-65535.` crash; an
empty zone reported a connection error instead of the module's
uncaught `string index out of range`; empty/over-long record labels
reported krikri's plugin-error prefix instead of the module crash
`A DNS label is empty.` / `A DNS label is > 63 octets long.`; a
`TYPE65536` record type reported a Record error instead of the
uncaught out-of-range crash; an empty label in the server name
reported "Failed to resolve" instead of the wrapped
`DNS resolution error ... A DNS label is empty.`; gss-tsig with an
IP server reported the missing-gssapi library line instead of
`server must be a FQDN`; and two missing required arguments named
only the first. All nine shapes are pinned here against refused /
unresolvable connections only, so no DNS server is needed.
`expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`.

**Limit.** The crash/error blocks embed this host's interpreter
discovery warning and scratch paths (normalized to `<WORK>`); the
recorded transcript assumes a localhost target whose python3 can
import dnspython (the same assumption the live nsupdate cases
make). GSS-TSIG negotiation against a real Kerberos-backed server,
and every success-path wire exchange, belong to the live round:
the fake-DNS flows are pinned in-process by
test/unit/nsupdate_validation_test.cr / nsupdate_message_test.cr
and test/integration/nsupdate_test.cr instead.

**Host independence (issue #2954).** The module imports gssapi before
it looks at the server, so on a target without python3-gssapi the
gss-tsig task reports the missing-library line (in real ansible too)
instead of `server must be a FQDN`. That task puts the empty
`pystub/gssapi` package on PYTHONPATH so the transcript does not
depend on the host having the library.
