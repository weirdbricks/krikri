# #2549 - template `{% include %}` search path

- Issue: https://github.com/weirdbricks/krikri/issues/2549
- Class: krikri `template` action plugin - the loader krikri-jinja
  resolves `{% include %}` / `{% import %}` / `{% extends %}` names through

**Verified against real ansible-playbook 2.21.6** (`bin/krikri-capture-case`):

ansible-core's template action plugin builds the Jinja search path from
the task's own `ansible_search_path`, then its DataLoader basedir, then
the resolved template's directory, expanding each entry to
`<dir>/templates` and `<dir>` in that order
(`plugins/action/template.py`). Three consequences, all visible here:

1. A play task's `ansible_search_path` is just the playbook directory, so
   `<playbook_dir>/templates/` is searched BEFORE the template's own
   directory: `tpl/site.j2`'s `{% include "inc.j2" %}` resolves to
   `templates/inc.j2`, never to the sibling `tpl/inc.j2` (which reads a
   variable no play defines - a src-dir-first order fails the task with
   `'only_the_shadowed_copy_reads_this' is undefined`).
2. A role task's list adds the role root and its `tasks/` dir, so a role
   template can include a file shipped in the PLAYBOOK's `templates/`
   directory at all (`roles/inc/templates/role.j2` -> `templates/shared.j2`).
3. A name no entry holds raises Jinja2's `TemplateNotFound`, whose text
   lists every path tried; real wraps it as
   `Error rendering template: '<name>' not found in search paths: '<p>', ...`
   and its `<<< caused by >>>` stanza points at the TEMPLATE file.

krikri instead rooted its loader at the template's own directory plus a
`templates/`-ancestor guess, so (1) picked the wrong file, (2) failed the
role task with `template "shared.j2" not found`, and (3) printed the
engine's own `Failed to render template: line 1: template "x" not found`.

`expected.out` was captured from ansible-core 2.21.6, never from krikri.
