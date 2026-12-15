# #2915 - nsupdate must fail on missing dnspython before any DNS traffic

- Issue: https://github.com/weirdbricks/krikri/issues/2915
- Class: tier 1 behaviour (a target without dnspython fails before any DNS
  traffic; krikri sent the exchange and, against a live server, would have
  applied the update) plus tier 2 output (different failure payload).

**What diverged.** `community.general.nsupdate` declares its dnspython
dependency at import time and calls `deps.validate(module, "dnspython")`
after AnsibleModule's argument checks and before the module body's own
empty-record check, so a target whose Python cannot import `dns` fails with
`missing_required_lib("dnspython", url="https://github.com/rthalley/dnspython")`
without a single packet. krikri implements the module natively (its own DNS
wire-format encoder in `plugin_helpers/nsupdate_message.cr`), never needs the
library, and so carried on past real's gate and reported the resolver error
instead - `DNS server error: (ConnectionRefusedError): [Errno 111] Connection
refused` for the issue's unreachable 127.0.0.1, and a real record update
against a live server.

**Fix.** `plugins/nsupdate.cr` reproduces the gate at real's position in the
flow (after the argument checks, before the empty-record check), using the
shared `Krikri.missing_python_library` probe with the same six imports the
module's `deps.declare` block makes. `Krikri.missing_required_lib_message`
grew the `url:` argument basic.py appends as "See <url> for more info.", which
real's dnspython wording needs and no krikri caller could express before. The
result carries the message only: real passes the dependency traceback as a
string `exception`, which its display keeps out of the `[ERROR]` header (the
#2909 shape), and the registered result's `exception` is the same
`(traceback unavailable)` placeholder real templates it to.

**Fixture.** The issue's playbook, verbatim. A stub `dns` package under
`poison/` raises ImportError so every interpreter is in the no-dnspython state
the issue's venv was in regardless of what the machine has installed; the
play's `environment:` carries it to real's module process, and `env.txt` pins
it on PYTHONPATH for krikri's own plugin process. `inventory.ini` pins
`/usr/bin/python3` so the message's interpreter path is machine-independent.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.
