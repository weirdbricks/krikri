# 2050 - copy: an empty content heads its diff with the staged tempfile

- Issue: https://github.com/weirdbricks/krikri/issues/2050
- Role: none - kpg playbook `000030-multi-async_status-chaos`, play #30.1's
  `Copy #30.1` task
- Evidence: the issue body's captured transcript (that round's directory is
  gone; this case is the issue's own task with the dest moved into the case)

## What diverged

ansible-core's copy ACTION plugin computes the diff in `_get_diff_data`, and
it heads the after side with the destination only when its `content` argument
is truthy (`if content: diff['after_header'] = destination`, else the staged
`source`). A falsy content - an empty string, or an empty mapping/list - takes
the else branch, where `source` is the `tempfile.mkstemp(prefix='.')` file the
action wrote the content into under DEFAULT_LOCAL_TMP:

    --- before: <WORK>/dest.txt
    +++ after: <WORK>/home/.ansible/tmp/ansible-local-<RND>/.<RND>

krikri used the dest as `after_header` for every content copy, so it printed:

    --- before: <WORK>/dest.txt
    +++ after: <WORK>/dest.txt

Live-verified against ansible-core 2.21.6: `content: "x"` heads the after side
with the dest, `content: ""` with the staged file. The staged file's random
components are masked by `Krikri::DivergenceTranscript` (the copy action's
`ansible-local-<pid><rnd>/.<rnd>` path moves between any two runs of real
ansible, like npm's log stamp).

## Case

The issue's task with the dest pointing at the case's own pre-existing
`dest.txt` (check mode never writes, so the file has to ship as input) and
`delegate_to` dropped because the case runs on localhost. `flags.txt` carries
`--check` and `--diff`, the round's invocation. `expected.out` is
`bin/krikri-capture-case`'s capture from ansible-core 2.21.6.
