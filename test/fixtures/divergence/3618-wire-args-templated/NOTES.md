# 3618 - whole-template task `args` keyword remains supported

- Issue: https://github.com/weirdbricks/krikri/issues/3618
- Class: parser / ModuleArgsParser templated args regression guard

## What diverged

Not a divergence: a whole-template `args: "{{ myargs }}"` resolves to a
mapping and must keep working while invalid shapes are refused. This case pins
the real ansible-core 2.21.6 transcript (with the argsplat warning) after the
args-keyword validation change.
