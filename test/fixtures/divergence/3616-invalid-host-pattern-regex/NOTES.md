# #3616 - invalid `~regex` host pattern crashes instead of controlled error

- Issue: https://github.com/weirdbricks/krikri/issues/3616
- Area: inventory host-pattern matching

**What diverged.** Crystal's `Regex.new` raises `ArgumentError` for `~(`,
so krikri escaped with a Crystal stack trace where real ansible-core 2.21.6
prints `[ERROR]: Invalid host list pattern: ~(` and exits 1. The regex
branch now raises the controlled error, which the playbook CLI reports the
same way for play `hosts:` patterns and `--limit`.

`expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`.
