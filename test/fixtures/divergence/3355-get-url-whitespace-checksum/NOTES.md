# #3355 - get_url treated a whitespace-only checksum: value as absent

- Issue: https://github.com/weirdbricks/krikri/issues/3355
- Found by: code-quality audit of `plugins/get_url.cr`, no round repro of its own.
- Task: `get_url` with `checksum: " "`.

**What diverged.** Real get_url's `if checksum:` gate is Python truthiness, so
only the empty string means "no checksum given". A whitespace-only value is
truthy, does not contain ":", and fails the split with `The checksum parameter
has to be in format <algorithm>:<checksum>` (whereas the empty string means
"no checksum given"). krikri stripped before testing for emptiness and silently
skipped checksum verification, proceeding to the request.

**Fixture.** A minimal localhost repro with a dead port-1 URL; the checksum
parse fails before any request, so both engines report the same failure result.
`env.txt` sets `PYTHONWARNINGS=ignore::UserWarning` to suppress an unrelated host
cryptography import warning from the recording. `expected.out` was captured from
real ansible-core 2.21.6 via `bin/krikri-capture-case`.
