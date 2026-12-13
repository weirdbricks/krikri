# 2569-docker-login-daemon-api-store

Issue: https://github.com/weirdbricks/krikri/issues/2569

krikri covered only 11.1% of a real docker_login round (9 of 81 kpg
cases) - the module's state=present path ran `docker login`, needed a
docker binary and a reachable registry, ignored check mode, and returned
a synthesized `login_result` (`serveraddress`/`username`) instead of the
daemon's own POST /auth answer. A real community.docker 5.2.1
docker_login never runs the CLI: it authenticates with the DAEMON's
POST /auth and then DockerFileStore writes/erases `auths[<registry>]`
itself (indent=4, sort_keys=True), or delegates to a configured
docker-credential-<name> helper.

The play starts a fake Docker daemon on an OS-assigned loopback port
(`fake_daemon.py`, a threaded stdlib HTTP server that writes its port to
a scratch file - no registry, no docker binary, no machine mutation
outside the scratch tree; a UNIX socket cannot be used because the
replay's scratch path exceeds the 107-byte socket-path limit) so both
engines see the same /version and /auth answers, then pins:

- fresh login: `changed: true`, `login_result` = the daemon's
  `{"Status": "Login Succeeded", "IdentityToken": ""}`, config written;
- second login: no POST, `changed: false`, `login_result` = the stored
  authcfg minus password (`username`, `email: null`, `serveraddress`);
- the config file's exact bytes via slurp+b64decode;
- logout: `changed: true`, `login_result: {}`.

Further divergences fixed under the same issue and pinned in-process by
test/integration/docker_login_local_test.cr (no expected.out can cover
every one): the GET /version round trip and its failure wording, the
1.25 daemon minimum, check mode, alias precedence (`url:`/`docker_url:`),
scheme-prefixed auth keys, empty/null registry_url, malformed auths
entries, credential-helper dispatch, and the relative config_path
`[Errno 2]` crash.
