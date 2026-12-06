# ctorgalson.vim: a braced `when:` over a check-mode-skipped register

The role's setup include registers a `shell:` task's stdout, then gates a
`fail:` on `vim_version_string.stdout is version('8.0', '<')`. Under
`--check` the shell task never runs, so real registers `stdout` as an empty
string and the version test raises "Input version value cannot be empty".

krikri evaluated that test while RENDERING the all-template `when:` and let
the test plugin's `TestPluginError` escape `evaluate_when` unrescued, so the
failure never reached the conditional-error funnel: inside the role's
`include_tasks:` file it degraded into a per-task "Failed to load included
tasks: ..." line, and at the top level it crashed the whole run with an
unhandled exception. Both now print real's `[ERROR]` chain, caused-by stanza
and fatal line.

- issue: #2392
- role: ctorgalson.vim (ubuntu, round 29942040)
- phase: check (block 9, task tasks/setup.yml:11)
- divergence: ansible=[fatal] krikri=[failed]

## Corpus fit

`playbook.yml` is the role's own `include_tasks: setup.yml` statement and
`setup.yml` is the two tasks it loads, both verbatim from
`roles/ctorgalson.vim/tasks/`. `flags.txt` supplies `--check`, which is what
leaves the shell task skipped and its registered stdout empty; without it the
shell would run and the version test would get a real string. `expected.out`
was captured with `bin/krikri-capture-case` from real ansible-core 2.21.6.
