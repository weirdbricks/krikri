# #2732 - core filters ignore or skip validation of documented arguments

- Issue: https://github.com/weirdbricks/krikri/issues/2732

**What diverged.** Six core filters accepted arguments they validate in
ansible-core 2.21.6:

- `regex_replace` ignored `count=`/`mandatory_count=`: `'aaa' |
  regex_replace('a', 'b', count=1)` answered `bbb` (real `baa`), the
  positional form `('a', 'b', 1, 0, 2)` answered `bbb` (real `bba`), and a
  mismatched `mandatory_count` silently succeeded instead of failing
  `'a' should match 2 times, but matches 0 times in 'a'` (real prints the
  count ARGUMENT there, not the substitution total).
- `to_json` ignored `indent=`/`ensure_ascii=`: `indent=2` stayed on one line
  and `ensure_ascii=false` still escaped `é` as `\u00e9`.
- `combine` never validated `list_merge` or its operands:
  `list_merge='nope'` merged silently instead of failing `merge_hash:
  'list_merge' argument can only be...`, and a non-dict term merged instead
  of failing `failed to combine variables, expected dicts but got a
  '_AnsibleLazyTemplateDict' and a 'int'.`
- `checksum` ignored a second positional argument, where real calls it and
  fails `'str' object is not callable`.
- `vault` accepted a secret given both positionally and by name, where real
  fails `do_vault() got multiple values for argument 'secret'`.
- `replace` accepted a missing `new` (rendering `ac` for `'abc' | replace('b')`),
  where real fails `do_replace() missing 1 required positional argument:
  'new'`.

**Fixture.** One task per sub-case, the failing ones `ignore_errors: true` so
every shape is recorded. `expected.out` is real ansible-core 2.21.6.
