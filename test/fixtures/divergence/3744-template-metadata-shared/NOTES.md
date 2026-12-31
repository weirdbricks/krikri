# 3744 - template action duplicates LookupPlugins template metadata helpers

Issue: https://github.com/weirdbricks/krikri/issues/3744

The template action plugin kept its own copy of Ansible's
generate_ansible_template_vars metadata instead of sharing the generator
the template lookup used. The copy lacked template_uid and template_mtime,
clobbered a user-defined ansible_managed, used the resolved path as
template_path, and rendered template_run_date as a UTC string. Both paths
now call the shared PluginHelpers::TemplateMetadata generator, so
ansible-core 2.21.6's metadata variables match.
