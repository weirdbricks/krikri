# 2751 - the lines lookup dropped blank output lines

- Issue: https://github.com/weirdbricks/krikri/issues/2751

## What diverged

`ansible.builtin.lines` returns `stdout.splitlines()`, so interior blank
output lines are `""` entries (only the final terminator is dropped). krikri
rejected every empty line, losing real output; a plain `lookup()` therefore
missed the empty field in its comma-joined result and `query()` lost the
element.

## What this case pins

Plain `lookup()` and `query()` of `printf "a\n\nb\n"`, leading blanks,
repeated trailing blanks, empty output, a lone newline (one empty line),
`wantlist=true`, two terms concatenated, CRLF blank lines, and the
hand-rolled evaluator's arm through a `command:` argument.

Non-string terms are not pinned: real fails them with Python's
`'_AnsibleTaggedInt' object is not iterable` / Popen type error, which is a
separate tagged-type-provenance gap (krikri currently runs the rendered text
as a command and fails with a shell exit code instead).

`expected.out` is real ansible-core 2.21.6's transcript, captured with
`bin/krikri-capture-case` (never from krikri).
