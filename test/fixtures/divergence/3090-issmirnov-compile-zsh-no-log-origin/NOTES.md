# #3090 - issmirnov.compile_zsh: a templated no_log: fact read Origin

- Issue: https://github.com/weirdbricks/krikri/issues/3090
- Role: `issmirnov.compile_zsh` (rocky), round `round29961230`
- Class: output gap (missing INJECT_FACTS_AS_VARS block)

## What diverged

`issmirnov.compile_zsh`'s `install` task templates
`no_log: "{{ ansible_os_family == 'RedHat' }}"`. Real ansible-core 2.21.6
templates the keyword as its own YAML scalar and reports the deprecation
Origin at the keyword's value token (`main.yml:72:13`). Krikri's no_log
resolution rendered the expression without registering the keyword's value
token as the deprecation site, so the Origin lookup returned nil and the
whole block was dropped.

## Case

The failing task keeps the real role's `ignore_errors`, `register` and
templated `no_log:` keywords; only the shell compile is replaced with a
command that fails harmlessly against localhost (`/bin/false`), since the
divergence is the keyword templating's deprecation Origin. `expected.out` is
`bin/krikri-capture-case`'s capture from ansible-core 2.21.6.
