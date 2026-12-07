# #2429 - elreydetoda.textbelt: output differs between ansible-playbook and krikri-playbook

- Issue: https://github.com/weirdbricks/krikri/issues/2429
- Role: `elreydetoda.textbelt`, round round29943910 (`logs___1796634152`)
- Class: output gap (`TASK [elreydetoda.textbelt : outputting textbelt response if failed to send]`)

**What diverged.** The role's `sending textbelt api call` uri task posts to
textbelt.com, whose Cloudflare + fly.io front end answers with the app's JSON
error and **two** `Server-Timing` response headers: Cloudflare's
`cfCacheStatus;desc="DYNAMIC"` and fly.io's
`cfEdge;dur=..,cfOrigin;dur=0,cfWorker;dur=..`. `urls.py`'s `fetch_url` is
deliberately not lossy about a repeated header - it appends every repeat with
`', '` ("Don't be lossy, append header values for duplicate headers") - so
Ansible's registered `server_timing` carried both values. krikri kept only the
LAST duplicate value, so the debug task printed
`cfEdge;dur=..,cfOrigin;dur=0,cfWorker;dur=..` with Cloudflare's value dropped,
and the two transcripts' bytes differed (1718 vs 1683 B) on that line alone.

**Fixture.** The role's `tasks/main.yml` is copied verbatim (with its own
`defaults/` and `vars/`), and its `textbelt_url` default is overridden to the
stub beside this playbook. `textbelt-stub.py` answers the POST the way
textbelt.com's front end does - two `Server-Timing` headers - with Date and
Server pinned so the transcript compares byte for byte, and exits on its own so
the backgrounded shell leaves no daemon behind. The role's own `failing if text
didn't send` task then aborts the play, exactly as it did in the round.

**Fix.** `plugins/uri.cr` joins a repeated response header's values with
`', '` in response order, matching `fetch_url`, instead of keeping the last one.
