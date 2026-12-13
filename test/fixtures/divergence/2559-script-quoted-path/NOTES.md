# #2559 - script: a quoted local path with spaces is a valid command line

- Issue: https://github.com/weirdbricks/krikri/issues/2559
- Class: krikri `script` action path parsing

**Verified against real ansible-playbook 2.21.6.** The script module
documentation says a local script path containing spaces must be quoted,
and `ansible/plugins/action/script.py` runs `shlex.split(raw_params)` to
find the leading path before replacing that token with its staged copy.
Krikri split on the first whitespace run instead, so
`script: '"files/hello world.sh" one "two words"'` looked for a file named
`"files/hello` and failed with a loader "Could not find or access" error,
while real ran the script with both arguments.

The replay asserts the registered result and the recap, which is the whole
observable transcript. `expected.out` was captured with
`bin/krikri-capture-case` from ansible-core 2.21.6, never from krikri.
