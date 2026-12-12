# #2562 - debconf-show failures in `get_selections`

- Issue: https://github.com/weirdbricks/krikri/issues/2562
- Class: output gap (a failed task where krikri kept going, and a crash wording)

**What diverged.** debconf.py's `get_selections` runs
`module.run_command([debconf-show, pkg])` and then two things krikri did
not mirror:

1. a non-zero exit is `fail_json(msg=err)`. krikri redirected stderr to
   `/dev/null`, ignored the rc and treated the run as an empty selection
   map, so a locked or unreadable debconf database made the task seed the
   question and report `changed` where real aborted with the probe's
   stderr.
2. `(key, value) = line.split(':', 1)` is unconditional, so a line without
   a separator (a stored newline makes debconf-show print a continuation
   line) raises `ValueError: not enough values to unpack (expected 2, got
   1)`. krikri skipped value-less lines and returned a truncated map.

**Fixture.** `pathbin/debconf-show` stands in for the client: `showfail`
exits 1 with a locked-database message and `unpackfail` prints a
separator-less line. `PATH` is the module process's own environment, so
the replay never reaches the host's debconf database;
`pathbin/debconf-set-selections` would record any write a regression
attempts.
