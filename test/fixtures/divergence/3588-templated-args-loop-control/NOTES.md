# #3588 - templated args: and loop_control.loop_var/index_var/pause

- Issue: https://github.com/weirdbricks/krikri/issues/3588
- Task: debug/args: templates, loop_control loop_var/index_var/pause
- Class: tier 1 behaviour (args/loop_control values ignored)

**What diverged.** A templated `args:` string was evaluated only for its
warning and its value was discarded instead of being merged into the module
args as data (with the module's own args winning and no second render of the
resolved values). Templated `loop_control.loop_var` / `index_var` were
validated but the rendered names were never bound, invalid names raised no
error, and `loop_control.pause` was not implemented at all. The pause timing
itself is covered by a dedicated timing regression test (the transcript
cannot show wall-clock waits).
