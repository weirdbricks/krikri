# 3782: template action overwrites ansible_host with the execution host alias

Issue: https://github.com/weirdbricks/krikri/issues/3782

Real ansible's template action copies task_vars and adds
generate_ansible_template_vars metadata but never rewrites ansible_host, so a
template sees the host's inventory ansible_host (127.0.0.1 here). krikri's
prepare_template_vars_json unconditionally set ansible_host to @host.name,
rendering `ansible_host=web1` instead.
