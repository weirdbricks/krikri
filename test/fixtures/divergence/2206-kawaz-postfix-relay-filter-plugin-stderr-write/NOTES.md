# kawaz.postfix_relay: filter plugin's import-time stderr write

- issue: #2206
- role: kawaz.postfix_relay
- round dir: /home/labros/git_work/krikri-role-tester/logs___1796193418/kawaz_postfix_relay
- phase: cold only (block 6)
- task: setup configs
- round versions: krikri 0.9.3370 (debug), ansible-playbook [core 2.21.6]

## Divergence

The role ships `filter_plugins/to_smtp_credentials.py`, whose `re.search('email-smtp\.…')`
is a non-raw string: Python 3.12+ raises a `SyntaxWarning` while the plugin file is
imported. Real ansible imports a role's filter plugins inside the WORKER, whose
stdio `WorkerProcess._detach` replaces with buffers, and after the task it reports
whatever landed there (`worker.py`, "errantly sent data directly to stderr"):

    [WARNING]: WorkerProcess for [testhost/TASK: kawaz.postfix_relay : setup configs] errantly sent data directly to stderr instead of using Display:
        …/filter_plugins/to_smtp_credentials.py:22: SyntaxWarning: invalid escape sequence '\.'
          m = re.search('email-smtp\.([a-z0-9-]+)\.a

krikri imports the same file in its controller-side python wrapper
(`PythonFilterRunner`) and read only the `[DEPRECATION WARNING]` lines out of that
process's stderr, so the whole block was missing:

    ansible: 1137 B   krikri: 818 B

It is cold-only because the warning is emitted on a bytecode-cache miss: the warm
run reuses the `__pycache__` the cold one left behind.

## Fix

`PythonFilterRunner` now keeps whatever the wrapper's plugin files wrote straight
to stderr (minus the deprecation lines it already replays through Display) and,
when that happens while a task runs, reports it with real's wording, its
256-character limit and its four-space indent. `TaskExecutor#execute_task` names
the host and the role-qualified task for the duration of the task, so the block is
attributed exactly as real attributes it. Nothing is printed for a write outside a
task, matching real's worker-only report.

## Corpus fit

`playbook.yml` is the round's site.yml with the target adapted to localhost and the
role trimmed to the `setup configs` task that first loads `filter_plugins/` (the
round's later tasks need a real postfix install). `roles/` is the role's own
`tasks/main.yml`, `vars/main.yml`, `defaults/main.yml` and the plugin file.

The plugin file keeps its real filter bodies but writes its stderr noise directly
(`sys.stderr.write`) and spells the regex as a raw string. Two reasons: real
truncates the report to 256 characters, and the `SyntaxWarning` text starts with
the plugin file's ABSOLUTE path - its cut point therefore depends on the length of
the scratch directory, which differs between the capture and every replay; and a
`SyntaxWarning` only fires while no bytecode cache exists. The direct write is the
same trigger (a controller-side plugin write reaching the task's own stderr) and is
stable across replays. `expected.out` was captured with `bin/krikri-capture-case`
from real ansible-core 2.21.6.

The real role's own plugin file was verified too, against real ansible, with both
engines running the round's play from equally long work directories: the block is
byte-identical, trailing blank line included. A round re-run still compares work
directories whose names differ in length (`work/engines/ansible` vs
`work/engines/krikri`), and real's 256-character cut of the SyntaxWarning then
lands one character apart - the path prefix, which is all that differs, carries the
whole warning.
