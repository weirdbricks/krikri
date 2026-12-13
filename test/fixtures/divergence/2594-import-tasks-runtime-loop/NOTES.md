# #2594 - a looped import inside a runtime-included file

- Issue: https://github.com/weirdbricks/krikri/issues/2594
- Task: `include_tasks:` loading a file whose `import_tasks:` carries a
  loop

**What diverged.** the static import is parsed when the dynamic include
loads it, and real re-raises the AnsibleParserError out of the strategy,
ending the whole run at the include's TASK banner (rc=4, no "included:"
line). krikri's runtime-include rescue swallowed the parse error or ran
the import anyway.
