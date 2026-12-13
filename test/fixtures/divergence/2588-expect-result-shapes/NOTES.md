# #2588 - expect result shapes follow expect.py's own result dict

- Issue: https://github.com/weirdbricks/krikri/issues/2588
- Class: output gap (wrong/missing registered result keys, wrong failure
  wording, and a prompt left unanswered until the timeout)

**What diverged.** ansible.builtin.expect builds ONE result dict
(`cmd`, `stdout`, `rc`, `start`, `end`, `delta`, `changed`) before it
checks `rc`, so its `command exceeded timeout` and `non-zero return code`
exits carry the timing fields too, and a `None` rc is dropped from the
exported result entirely. krikri emitted only `changed`/`msg`/`stdout` and
a literal `"rc": null` for a timeout, and dropped `cmd`/`start`/`end`/
`delta` on both failures. Five smaller gaps came from the same module
body and pty loop:

- `timeout: null` is skipped by `if timeout is not None`, disabling the
  deadline; krikri ran it through the string conversion and failed.
- check_type_int goes through decimal.Decimal, so native floats that are
  whole (`2.0`), native `true` (Python bool is an int) and integral string
  spellings convert; a non-integral float reports
  `<class 'float'>` and the bare repr.
- response values go through `to_bytes()` (`str()`), so a YAML int, bool
  or null is sent as `1234`/`True`/`None`; krikri raised a cast error.
- `echo` uses check_type_bool's full spelling set, so `echo: y` (a YAML
  string) echoes; krikri only accepted true/yes/1.
- pexpect answers prompts from its already-buffered text and calls
  expect() again after every response, so two occurrences that arrived in
  one read are both answered; krikri scanned once per read and the second
  prompt stalled until the timeout. The exhausted-list message also
  interpolates pexpect's bytes `child_result_list[-1]`, i.e. Python's
  bytes repr (`b'Q1: '`) including the matched prompt.

**Fixture.** Localhost `ansible.builtin.expect` tasks against a script the
case ships (`ask.py`), covering: an int response with `echo: y`, two
prompts in one write answered by one string response, a list response
exhausted by the second buffered prompt, a one-second timeout, a child
exit 3, and `timeout: null`. `expected.out` was captured from real
ansible-core 2.21.6 via `bin/krikri-capture-case`. The registered results
are dumped with `| to_json`, whose escaped `\"start\": ...` spellings are
the escaped form of TIMING_FIELD's placeholders.
