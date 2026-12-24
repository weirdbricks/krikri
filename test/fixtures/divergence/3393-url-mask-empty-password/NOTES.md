# #3393 - rpm_key's local mask_url drifted from urls.py mask_url

- Issue: https://github.com/weirdbricks/krikri/issues/3393
- Found by: code-quality audit of `plugins/rpm_key.cr`, no round repro of its own.
- Task: `rpm_key: key: "http://user:@127.0.0.1:1/k.asc" state: present`.

**What diverged.** Ansible's `urls.py mask_url` picks its masking branch on
the password's truthiness, so a URL with an empty password (`user:@host`)
passes through byte for byte. The plugin's private copy rebuilt the URL
from parsed components and masked it as `****:****@host`. The plugin now
uses the shared, live-verified `PluginHelpers::UrlMask.mask` that `uri`
and `get_url` already use.

**Fixture.** Port 1 has no listener, so both engines report the refused
connect in `fetch_url`'s URLError wording; `fakebin/rpm`/`rpmkeys` satisfy
the module's binary preconditions. `env.txt` sets
`PYTHONWARNINGS=ignore::UserWarning` to suppress an unrelated host
cryptography import warning from the recording. `expected.out` was
captured from real ansible-core 2.21.6 via `bin/krikri-capture-case`.
