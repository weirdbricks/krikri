# #2634 - podman_image: the reported podman call sequence and result keys

- Issue: https://github.com/weirdbricks/krikri/issues/2634
- Module: `containers.podman.podman_image` (pinned release 1.17.0)
- Class: behaviour / structured output - a registered result's
  `podman_actions`, `image` and several failure messages differed from real
  ansible-playbook's for the same host and the same task

**The round row was not this bug.** The `kpg_playbook` row this issue was
filed from (`000027-multi-podman_image-chaos.yml`, run `kpg___1796173092`)
carries signature `ed90c2138492`, which `triage_group` had already filed as
issue #2186 - the arch/platform mutual exclusion 1.20.2 added, fixed in
`71480f269c`. Replaying that playbook on current main is byte-identical, so
the row no longer diverges.

**What a full review of the module did find.** The discovery playbooks for
this module almost always die in the *argument spec* (their random argument
sets carry `pull_policy`/`retry`/`platform`, which 1.17.0 rejects), so the
module BODY was never exercised. Its code had drifted from
`podman_image.py` on every path, in ways only visible in a registered
result:

- `podman_actions` / `image` - real's `find_image()` runs
  `image exists`, an `inspect`, `image ls --format json` and a second
  `inspect`, and the result's `image` is the `image ls` list. krikri ran
  `image ls` + `inspect` only and concatenated both lists into `image`.
- the pull argv had lost `-q` (and the flag order), and krikri compared
  image IDs through an extra `image inspect --format '{{.Id}}'` pair real
  never runs; real compares the before/after `Digest` (so a `force: true`
  re-pull onto the same digest is `changed: false`).
- `state: absent` never ran `find_image()`/`find_image_id()`, and always
  passed `-f` where real appends `--force` only for `force: true` - so an
  image a container still used was silently destroyed here and is podman's
  own failure in real. Its failure also joined podman's stderr with `": "`
  where real uses `". "` (both pinned below by the `-inuse` task).
- `pull: false` on a missing image reported `Failed to pull image ...`
  instead of `Failed to find image ... locally, image pull set to False`.
- `state: build`/`path:`, `push:` and `state: quadlet` were not implemented
  at all - each fell through to a pull, so a build reported
  `Pulled image ...` (or `Failed to pull image ...`) instead of building,
  pushing or writing the quadlet file.
- `build.bogus`/`push_args.bogus` suboption keys were accepted; real fails
  them with `Unsupported parameters for (...) module: build.bogus.` and
  lists that parent's own suboptions.
- a no_log `password` was censored in `msg` only, so real's
  `--creds user:********` inside `podman_actions` leaked it here
  (covered by the plugin's own unit tests, not by this fixture, which
  carries no credentials).

**Fixture.** Every state the module body implements, each registered and
dumped, with `executable:` pointing at this directory's own `podman` stub -
so no daemon or registry is involved and the call sequence is pinnable on
any machine. `env.txt` points `ANSIBLE_COLLECTIONS_PATH` at the case's own
`envcoll` tree, which ships containers.podman 1.17.0: the 2.21.6 tree this
box captures with bundles 1.21.2, whose `podman_image` is a rewrite with no
`find_image()` probes and a `-q`-free pull. `expected.out` was captured with
`bin/krikri-capture-case` from real ansible-core 2.21.6 with that tree in
place.
