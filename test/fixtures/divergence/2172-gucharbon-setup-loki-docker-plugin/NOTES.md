# #2172 - gucharbon.setup_loki's docker plugin task

- Issue: https://github.com/weirdbricks/krikri/issues/2172
- Role: gucharbon.setup_loki (rocky), round round29936027
- Class: output text - the task fails on both engines, with a different message

**What diverged.** The role ships its own `library/docker_plugin.py`, which
imports `ansible_collections.community.general.plugins.module_utils.docker.common`.
Real ansible builds the module payload on the controller and dies there,
before anything runs on the target:

```
[ERROR]: Task failed: Could not find imported module support code for ansible.legacy.docker_plugin. Looked for (['ansible_collections.community.docker.plugins.module_utils.common'])
```

krikri instead shipped the module to the host and let its python report the
import: `Task failed: Module failed: No module named 'ansible_collections'`.

**Why krikri had it wrong.** `PythonModuleRunner` staged the collection
module_utils it could find and started the module regardless of what it could
not find. ansible resolves every module_utils import *before* it builds the
zipsapp - `_find_module_utils` raises `Could not find imported module support
code for <fqn>. Looked for ([...])` when a required import resolves nowhere -
so the failure is a task-level one on the controller, never a module failure
on the host.

Two details of that message matter and are reproduced here:

- the candidate list is ansible's, one entry per spelling it tried: a
  `from <pkg> import name` is ambiguous, so it is `[<pkg>.name, <pkg>]` when
  neither exists, and just `[<pkg>]` for a plain `import`;
- community.general's own `meta/runtime.yml` redirects `docker.common` to
  `community.docker.common`, ansible stands a `sys.modules` alias shim in for
  the moved name and re-scans it, so the name in the error is the redirect
  TARGET - `community.docker...`, never the `community.general...` the module
  imports.

**Fix.** `PythonModuleRunner.resolve_collection_module_utils` now resolves the
payload the way the builder does (sorted pending list, ambiguous candidates,
collection routing redirects, top-level imports required and nested ones
optional) and reports the first required import nothing resolves; the
executor turns that into ansible's task-level failure. The staged files and
this failure come from the same walk, so nothing else about a python module's
payload changed.

**Fixture.** The role's failing include and its `docker_plugin.py` are
committed verbatim (`roles/gucharbon.setup_loki/`, whose `tasks/main.yml` is
trimmed to the one include issue #2172 diverged in - the loki install before
it mutates packages and systemd). The play only reaches that include. The
error is raised at payload-build time, so the case needs no docker daemon and
touches no host state.

The collections the message depends on are pinned in the case's own
`envcoll/` (`ANSIBLE_COLLECTIONS_PATH=envcoll` in `env.txt`): community.general
carries docker.common's redirect and community.docker ships the 5.x
`_common.py` instead, so both engines resolve the redirect to a target that is
not there - the exact state of the round's controller, and the reason the
error names `community.docker` rather than the `community.general` the module
imports. Pinning it keeps the case independent of whichever collections happen
to be installed on the box running it. `expected.out` was captured with
`bin/krikri-capture-case` from real ansible-core 2.21.6.
