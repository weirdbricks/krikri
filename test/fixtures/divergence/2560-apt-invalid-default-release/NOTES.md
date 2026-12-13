# 2560 - apt: an unknown `default_release` must fail before anything else

- Issue: https://github.com/weirdbricks/krikri/issues/2560
- Source: kpg playbook `000019-multi-apt-chaos.yml`, mutation "Jinja on
  default_release" (the generator wraps a random value in a Jinja
  expression, so the rendered release name is one no source carries)

## What diverged

apt.py's `main()` assigns `default_release` to `APT::Default-Release` and
reopens the python-apt cache before the `update_cache` pass and before any
state handling. The policy build validates the name against the configured
sources and raises `apt_pkg.Error: E:The value '...' is invalid for
APT::Default-Release as such a release is not available in the sources` -
an uncaught module exception, so the task fails with the crash brief and
nothing else, even when the package is already installed and would have
changed nothing.

krikri probed with `apt-get -o APT::Default-Release='...' check`, which
acquires the dpkg frontend lock first: as a non-root target user it exits
on "Unable to acquire the dpkg frontend lock" and never reaches the policy
build, so the probe matched nothing and the same task reported `ok`
(`{"changed": false, "failed": false, "cache_updated": false,
"cache_update_time": ...}`).

The fix runs the same python-apt call real makes (`apt_pkg.config[...] =
<release>; apt.Cache()`) under the module's own interpreter, through
`AptLockRetry#apt_default_release_crash`.

## What this case pins

`state: present` on `bash` (installed on any Debian host - the 1971/1974
apt cases pin the same way) with a release name no source carries, so the
transcript is version-free and needs no package mutation. Both the
[ERROR] block and the registered dict are pinned: a module crash keeps the
`Task failed: Module failed: ` prefix in `msg` and registers
`changed, failed, exception, msg`, unlike a fail_json rejection.

`expected.out` is real ansible-core 2.21.6's transcript, captured with
`bin/krikri-capture-case` (never from krikri).
