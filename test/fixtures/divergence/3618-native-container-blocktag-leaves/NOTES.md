# 3618-native-container-blocktag-leaves

- Issue: https://github.com/weirdbricks/krikri/issues/3618
- Class: Block-tag leaves in non-set_fact JSON containers

## What diverged

Container leaf rendering for debug/assert/fail msg, copy content and uri body did not apply the block-tag native typing rule, so block-tag-only leaves stayed rendered text.

Real types a block-tag leaf whose render is one output node natively (int/list); krikri kept the rendered text string.
