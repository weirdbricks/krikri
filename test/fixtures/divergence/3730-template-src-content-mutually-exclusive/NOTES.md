# 3730 - template with src and content is not rejected as mutually exclusive

- Issue: https://github.com/weirdbricks/krikri/issues/3730
- Class: template action plugin delegated copy mutex check

## What diverged

`ansible.builtin.template` with both `src:` and `content:` renders `src` and
silently deploys it on krikri. Real's template action rewires `src` to the
rendered temp file and delegates to the copy action plugin, whose
`src and content are mutually exclusive` check runs against the original
`content:` and fails the task.
