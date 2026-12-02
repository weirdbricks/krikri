# #2240 - aalaesar.deploy_ssl_certificate: an unknown filter hid the real failure

- Issue: https://github.com/weirdbricks/krikri/issues/2240
- Role: `aalaesar.deploy_ssl_certificate` (round `logs___1796237008`, ubuntu)
- Class: output gap (failure message)

**What diverged.** The role's very first task is an `assert:` whose `that:`
items compare two task vars, each of which renders a certificate or key
through a `community.crypto` FILTER:
`__deployssl_cert_content[0] | community.crypto.x509_certificate_info`
(`tasks/main.yml`), where `__deployssl_cert_content` itself is
`lookup('file', deployssl_pem_cert_src) | community.crypto.split_pem`
(`vars/main.yml`). With the sources absent - the round's `/tmp/cert.pem`
never existed - real ansible fails inside that `lookup`, so the transcript
reads `The lookup plugin 'file' failed: Unable to access the file
'/tmp/cert.pem': File not found. ...`. krikri did not implement the
collection's content filters, so the engine rejected the template while
COMPILING it and reported `No filter named
'community.crypto.x509_certificate_info'.` instead - a different failure
at a different point, before the lookup ever ran.

**Fixture.** The role's own `tasks/main.yml`, `vars/main.yml` and
`defaults/main.yml` are copied verbatim; only the two source paths are
pointed at a directory that does not exist
(`/tmp/krikri-divergence-2240-missing/`) so the case cannot accidentally
find a certificate lying around on the replay host. `become`/fact
gathering are dropped (the play fails on task 1 either way), keeping the
recap at `ok=0 failed=1` like the round's own transcript.
