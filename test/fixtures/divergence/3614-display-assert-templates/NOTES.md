# #3614 - assert whole-template/item-template values keep native type and lineage

- Issue: https://github.com/weirdbricks/krikri/issues/3614

The assert action plugin stringified/re-evaluated whole-template values:
an item template resolving to a list could pass instead of failing the
non-boolean conditional, a whole-template dict was refused as untrusted,
an empty template string became an undefined reference, and a whole-
template list replacement attributed the item failure to the `that:` line
instead of the list variable's definition. Native type and value Origin
are now preserved through both paths.
