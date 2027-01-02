# #3964 - atomic_move: missing "Could not replace" wording on failed rename

- Issue: https://github.com/weirdbricks/krikri/issues/3964
- Module: `ansible.builtin.deb822_repository` (broken out of #3870)
- Real: the module stages the rendered `.sources` content in
  `tempfile.mkstemp(dir=module.tmpdir)` and calls `AnsibleModule.atomic_move`.
  With a missing destination parent directory the first `os.rename` fails
  ENOENT, which basic.py wraps as `Could not replace <dest!r> with <src!r>.`
  (joined with the chained OSError's bytes paths).
- krikri before the fix wrote the destination directly with `File.write`, so
  the raw Crystal open error escaped; `BasePlugin#atomic_move` also re-raised
  the raw rename errno instead of basic.py's wording.
