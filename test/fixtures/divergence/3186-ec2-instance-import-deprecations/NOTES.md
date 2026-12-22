# #3186 - ec2_instance printed _text import deprecations real amazon.aws 11.5.1 does not

- Issue: https://github.com/weirdbricks/krikri/issues/3186
- Class: tier 3 warning block (three extra stderr lines on krikri only)

**What diverged.** `adyraj.kubernetes_instance` runs `ec2_instance` with no
collection requirements; real ansible on the round host resolved amazon.aws
11.5.1 (past its 11.3.0 migration off `ansible.module_utils._text`), so it
printed no import-deprecation block. krikri's baked amazon.aws record carried
no release version, so `CollectionIndex.module_provider_version` returned nil,
the 11.3.0 boundary counted nil as older, and the modeled 10.1.x fallback
emitted the one-time hint plus `to_native`/`to_text` lines.

**Fix.** The baked amazon.aws pin is now 11.5.1, and release-gated output also
follows a playbook-adjacent `collections/ansible_collections/<ns>/<coll>`
MANIFEST.json when the play ships one (real's loader searches that play-input
tree ahead of installed copies). The corpus case ships an amazon.aws 11.5.1
tree so the recording is independent of the controller's installed release and
the pre-fix engine's extra warning block fails the replay.

**Fixture.** `collections/ansible_collections/amazon/aws` carries the trimmed
11.5.1 closure `ec2_instance.py` imports; `expected.out` was captured from
ansible-core 2.21.6 with `bin/krikri-capture-case`.
