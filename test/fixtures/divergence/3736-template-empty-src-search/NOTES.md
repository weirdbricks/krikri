# 3736: template action's literal empty src short-circuited the search

Issue: https://github.com/weirdbricks/krikri/issues/3736

The template action returned a bare "Could not find or access ''" for a
literal `src: ""` without running Ansible's relative search. Real
ansible-core 2.21.6's path_dwim_relative_stack skips only the absolute
branch and still appends `<basedir>/templates/` and `<basedir>/`, so with a
templates/ directory beside the playbook the lookup resolves to that
directory and the subsequent read fails with `[Errno 21] Is a directory`.
