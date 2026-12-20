# #3118 - ec2_metadata_facts fetch-failure surface

- Issue: https://github.com/weirdbricks/krikri/issues/3118
- Class: structured-output + error-text divergence in the amazon.aws
  family krikri implements (ec2_metadata_facts' fetch_url error shape)

**What diverged.** The module fetches the IMDSv2 token with
`fetch_url`, and a failed fetch folds urllib's exception into
`info['msg']` and fails `Failed to retrieve metadata token from AWS:
{msg}` with the whole `info` dict under a `response` result key (and,
for a retryable failure, one `Retrying query to metadata service. First
attempt failed: {msg}` warning before the retry). krikri reported its
own `Could not reach the EC2 metadata service (...)` wording with no
`response` key and no retry warning.

**What this case pins.** The token-fetch failure over a dead proxy:
`Failed to retrieve metadata token from AWS: Request failed: <urlopen
error [Errno 111] Connection refused>` with
`response: {msg, status: -1, url}`, the retry warning, and the
argument-validation message (`metadata_token_ttl_seconds`) on the same
play.

**Fixture / determinism.** The metadata URLs are hard-coded to
169.254.169.254, so a direct fetch's failure tail depends on the
network topology of the machine ("timed out" here, "Network is
unreachable" or "No route to host" elsewhere, success on a real EC2
instance). `env.txt` routes the fetch at a dead local proxy instead
(`http_proxy=http://127.0.0.1:59999`): urlopen honors the proxy
environment (fetch_url's `use_proxy` default), and a refused local
connection words the failure identically on every Linux host. The
module file under `collections/` is the pinned amazon.aws 10.1.1 one
(see `3118-aws-error-surface/NOTES.md`); it imports only core
module_utils, so no amazon module_utils closure is carried here.
