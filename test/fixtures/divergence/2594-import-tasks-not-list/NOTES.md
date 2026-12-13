# #2594 - an imported tasks file must contain a list

- Issue: https://github.com/weirdbricks/krikri/issues/2594
- Task: `import_tasks:` whose target file is a mapping

**What diverged.** real's load_list_of_tasks refuses a truthy non-list
document with "included task files must contain a list of tasks" and
the document's own Origin (rc=4). krikri warned "Imported tasks file
must be a YAML list" and carried on with exit 0, silently dropping the
import.
