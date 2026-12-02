# #2186 - podman_image's argument-spec verdict came from a newer collection release than the one the round installs

- Issue: https://github.com/weirdbricks/krikri/issues/2186
- Playbook: krikri-playbook-generator `000027-multi-podman_image-chaos.yml`
  ("Podman_image #27.0"), kpg class `podman_image: check mode, chaos`
  (`WrongType on t0:state`)
- Class: output text - the task fails on both engines, on a different
  argument-spec check

**What diverged.** The generated task passes both `arch` and `platform`
(plus a non-string `state: 42`, and keys the pinned release does not
declare at all). Real ansible reported the spec's own first failure:

```
[ERROR]: Task failed: Module failed: value of state must be one of: absent, present, build, quadlet, got: 42
```

while krikri printed

```
[ERROR]: Task failed: Module failed: parameters are mutually exclusive: arch|platform
```

Both engines' `fatal:` line repeated their message.

**Why krikri had it wrong.** `containers.podman` 1.20.2 added a `platform`
option and an `arch`/`platform` mutually-exclusive group on top of the
1.17.0 spec. Issue #2026 grafted that 1.20.2 pair into
`plugins/podman_image.cr`'s `SPEC` and `data/argspecs.json` to match the
release its own podman-diff harness had installed, while the rest of the
port - no `pull_policy`/`retry`/`retry_delay`, and the modelled
`ansible.module_utils._text` import deprecation - stayed on 1.17.0, the
release krikri's baked capture pins and every round installs. Ansible
validates mutual exclusion before choices, so against the pinned release
the grafted group preempted the invalid-`state` failure real reports (and
against a 1.20.2 host the port would have modelled the wrong deprecation
trail). No single collection release matches a spec that has the 1.20.2
`platform` option but not the 1.20.2-era `retry` option.

**Fix.** Revert the 1.20.2 graft: `platform` is gone from
`plugins/podman_image.cr`'s `SPEC` and from the `mutually_exclusive` group
list, and `data/argspecs.json`'s `containers.podman.podman_image` entry is
the 1.17.0 capture again (no `platform`, no `arch|platform` group, no
`push_args.ssh`/`transport: scp`). The podman-diff harness now installs
1.17.0 too, so its own cases compare the same module the port targets.

**Fixture.** The failing task is copied verbatim, with only what localhost
requires: `hosts: localhost`, and the task's
`delegate_to: '{{ kpg_delegate }}'`, `delegate_facts:` and `notify:` (no
`Kpg handler` here) dropped. The argspec check rejects the arguments
before the module body runs, so nothing touches images, and `--check`
(flags.txt) is how the round ran it. `expected.out` was captured with
`bin/krikri-capture-case` from real ansible-core 2.21.6 plus
containers.podman 1.17.0 - the version
`krikri-playbook-generator`'s `collection_pins` installs on a reference
host, and the one this plugin's `argument_spec` is ported from. The
capture tool's own scratch `HOME` hides `~/.ansible/collections` and falls
back to the collections bundled with the `ansible` package (1.21.2, which
has the newer spec), so the capture ran with `ANSIBLE_SITE_PACKAGES`
pointed at a directory symlinking the 2.21.6 `ansible/` package next to
the pinned `ansible_collections/` tree; the tool's 2.21.6 check still
applies. Recording from the bundled tree would have pinned the very
verdict this case exists to reject.
