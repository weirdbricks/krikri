# #2139 - kpg docker_volume (chaos): an unloadable CA file hid the api_version error

- Issue: https://github.com/weirdbricks/krikri/issues/2139
- Playbook: `000012-multi-docker_volume-chaos` (krikri-playbook-generator)
- Class: output gap (module error message, wrong one reported)

**What diverged.** The task pairs a bogus `api_version: aoehtr` with
`validate_certs: true` and a `ca_path` that points at a regular file
which is not a PEM bundle. Real reports
`Error connecting: invalid version number 'aoehtr'`; krikri reported
`Plugin execution failed: SSL_CTX_load_verify_locations: ... no
certificate or crl found`.

**Why.** `DockerClient.build_tcp` built the OpenSSL context (whose
`ca_certificates=` setter loads the file immediately and raises on a
non-certificate) before parsing the pinned api_version. Real's
`AnsibleDockerClientBase.__init__` only stats the CA path in the vendored
`TLSConfig` - `os.path.isfile()` - and leaves the content to requests at
request time, so its client constructor's StrictVersion parse fails the
task first. The api_version parse now runs before the TLS context is
built, like real.

**Fixture.** The issue's `Docker_volume #12.0` task verbatim, with the
generator's `/tmp/kpg-work/dest-0440.txt` fixture path moved under
`playbook_dir` (its content there is the plain text the kpg image seeds,
not a certificate) and `delegate_to` dropped so it runs on the local
host. Nothing reaches a daemon: the api_version parse fails first.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6 + community.docker 5.2.1.
