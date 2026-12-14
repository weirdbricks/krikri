# #2766 - to_datetime accepts formats real rejects

- Issue: https://github.com/weirdbricks/krikri/issues/2766

**What diverged.** ansible's `to_datetime` parses only the documented default
format `%Y-%m-%d %H:%M:%S` when none is passed, and a mismatch is reported as
that filter plugin's own failure: `The filter plugin
'ansible.builtin.to_datetime' failed: time data '2000-01-01' does not match
format '%Y-%m-%d %H:%M:%S'`. krikri's filter returned nil on a parse failure,
so `'2000-01-01'` became nothing and the `strftime` after it failed with its
own `Invalid value for epoch value (%d/%m/%Y)` wording instead.

**Fixture.** The explicit-format task shows the accepted shape; the second
task is the issue's expression verbatim. `expected.out` is real ansible-core
2.21.6.
