# 2597-docker-image-build-args

Issue: https://github.com/weirdbricks/krikri/issues/2597

Root cause (verified vs ansible-playbook 2.21.6 + community.docker 5.2.1):
`docker_image_build`'s `ImageBuilder.add_args` renders build features krikri
ignored. krikri never passed `--add-host` (etc_hosts), `--shm-size`
(shm_size), `--secret` (secrets) or `--output` (outputs), always passed
`--tag` (real omits it whenever `outputs` is non-empty), and never ran real's
`ImageBuilder.__init__` validation: the `human_to_bytes(shm_size)` conversion
(before the buildx plugin gate, so a bad shm_size masks a missing buildx and a
nonexistent path), the buildx-version gates (>= 0.6.0 for type=env/value
secrets, >= 0.13.0 for more than one output), the tag/digest checks, and the
outputs fix-up that appends a `type=image,name=<name>:<tag>` entry when no
image output carries it. The replay's first task pins the resulting recorded
`command`; the other two pin the shm_size-ordering failure and the
buildx-version gate.

Two real behaviours the case pins deliberately:

- `secrets[].type=env` renders `env=None`: real reads `secret["src"]` (the
  file-only suboption) instead of `secret["env"]` in add_args, and validation
  makes `env` the required one, so `src` is always None. This is an upstream
  bug krikri reproduces for byte parity.
- `shm_size: 128M` prints as `--shm-size 134217728` (human_to_bytes), and
  `args`/`labels`/`etc_hosts` render key-sorted with booleans as
  `true`/`false` and a null value as `None`
  (`clean_dict_booleans_for_docker_api` + `dict_to_list`).

No docker daemon is needed: `fakebin/docker` answers the module's
`version`/`info`/`image ls` probes and succeeds the build, so real
ansible-playbook records the argv it built without a builder. The task
`environment:` values drive the stub's buildx plugin listing.
