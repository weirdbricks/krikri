# #3106 - unarchive's result carried `"files": []` without `list_files: true`

- Issue: https://github.com/weirdbricks/krikri/issues/3106
- Class: tier-2 structured output (registered result keys), found in the
  issue's own kpg byte-comparison batch (get_url / shared redirect
  handling, post-HTTP-308 axes)

## What diverged

unarchive.py only adds the member list when asked for it
(`if module.params['list_files']: res_args['files'] = handler.files_in_archive`),
so a plain task's registered result has NO `files` key at all. This engine
always carried `files: []` (its empty default), which showed up in every
`{{ r | to_json }}`/delegated-vars dump - three times over in the kpg row
that surfaced it (the nested delegated contexts), where real printed no
key at all.

## Fixture

Two registered tasks pin both shapes through the `files` key alone - the
plain result's key absence (as a `false` key-presence probe) and the
`list_files: true` result's member list. Only that key is surfaced: a
full `{{ r | to_json }}` dump also carries the dest dir's stat block,
whose `size` is a filesystem property (60 on tmpfs, 4096 on ext4) that no
recording can pin, and its `extract_results.cmd` would name this
machine's own tar path.

`expected.out` is `bin/krikri-capture-case`'s capture from ansible-core
2.21.6.

`umask.txt` pins 002: the archive's directory is 0775, so under a umask of
022 the extracted copy differs in mode and real ansible reports `changed`
for the later tasks too.
