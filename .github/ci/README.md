# The test container

CI runs the build, the suite, the release corpus replay and ameba in the image
described by `Containerfile`: Debian 13 with systemd, ansible-core at the
parity target, and an ordinary uid 1000 user. To reproduce a CI failure:

```bash
ENGINE=podman .github/ci/container.sh start
ENGINE=podman .github/ci/container.sh exec sh -c 'shards install && ./build.sh'
KRIKRI_DOCKER_TESTS=1 ENGINE=podman .github/ci/container.sh exec scripts/minitest.sh
ENGINE=podman .github/ci/container.sh stop
```

Use a checkout of its own: `bin/` and `.minitest_all.bin` built in the
container replace the host's. The compile lock inside the container is not the
host's, so hold the host's around a build (`flock
~/.cache/krikri-compile.lock ...`).

With rootless podman, files owned by the host's root (`/proc/version`) appear
owned by `nobody`, so the specs that expect a refused chown of it to report
`root` fail there and pass under CI's rootful docker.
