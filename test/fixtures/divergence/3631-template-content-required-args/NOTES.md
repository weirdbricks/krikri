# 3631 - template with content: and no src reports the action-level error

- Issue: https://github.com/weirdbricks/krikri/issues/3631
- Class: action-plugin required-arg check (template)

## What diverged

`template:` with `content:` and `dest:` but no `src:` failed with krikri's
generic `Missing required parameter: src` instead of ansible's action-level
`src and dest are required`. template.py never reads `content` at all; its
required check is `source is None or dest is None` and runs before anything
else, so a content payload cannot satisfy it.
