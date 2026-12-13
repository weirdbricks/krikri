# #2594 - YAML syntax errors in an imported file abort the run

- Issue: https://github.com/weirdbricks/krikri/issues/2594
- Task: `import_tasks:` whose target is not valid YAML

**What diverged.** the imported file goes through real's YAML loader, so
a syntax error is the whole-run "[ERROR]: YAML parsing failed: ..."
parser refusal (rc=4, Origin at the bad token). krikri's outer per-task
rescue swallowed the YAML::ParseException into a "Warning: Skipping
task" and exited 0.
