# #3106 - unarchive's module-side `src:` expansion and `file://` URL downloads

- Issue: https://github.com/weirdbricks/krikri/issues/3106
- Class: tier-1 behaviour (task failure vs success and failure text), found
  in the issue's own kpg byte-comparison matrix (get_url / shared redirect
  handling, post-HTTP-308 axes)

## What diverged

`src:` is a `type: path` arg, so AnsibleModule re-expands it with
check_type_path (`os.path.expanduser(os.path.expandvars)`) before main()
looks at it - a `~/x` src with `remote_src: true` resolves against $HOME and
every failure message names the EXPANDED value. This engine checked the raw
`~/kpg-u-src.tar` and reported `Source '~/kpg-u-src.tar' does not exist`
where real said `Source '<HOME>/kpg-u-src.tar' does not exist`, and could
not find an archive the raw spelling never names.

Second half: `src: file://...` with `remote_src: true` goes through
unarchive.py's `fetch_file` (the dispatch is `'://' in src`, any scheme),
which urllib's FileHandler serves like any other download. This engine
treated a `file://` src as a literal path and failed
`Source 'file://...' does not exist` where real extracted the archive.

Verified against ansible-core 2.21.6 (the #3106 kpg matrix).

## Fixture

The archive is copied into the case's scratch `$HOME` with a shell `cp`
(module-side $HOME on both engines - copy:'s own dest expansion is a
different bug class and must not decide this case), then read back through
the tilde spelling; the `file://` task names the shipped archive directly.
The last task pins the missing-src message text with its expanded path
(`<WORK>`-normalized, machine-independent).

`expected.out` is `bin/krikri-capture-case`'s capture from ansible-core
2.21.6.
