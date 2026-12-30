# 3743: template action's ansible_search_path omits appended basedir and template dir

Issue: https://github.com/weirdbricks/krikri/issues/3743

Ansible's template action extends the task_vars `ansible_search_path` list
in place with the loader basedir and the resolved template's directory
before copying task_vars for the render, so a template reading
`ansible_search_path` sees both appended entries. krikri built its Jinja
include search path in a separate local stack and left the task vars list
untouched, so the template saw only the playbook directory.
