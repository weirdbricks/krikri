# #3198 - yum_repository writes whole-span templated list params as JSON

- Issue: https://github.com/weirdbricks/krikri/issues/3198
- Role: galaxyproject.rabbitmq (rocky), round round29965803
- Class: behavioural bug - the dnf install that followed the repo setup
  failed on krikri because the generated .repo file was malformed.

## What diverged

The role loops its `yum_repository` task over `rabbitmq_yum_repositories`,
passing list-valued `baseurl` and `gpgkey` through whole-span templates
(`"{{ item.baseurl }}"`). Ansible's `check_type_list` hands the module a
real list and `'\n'.join(v)` writes one URL per configparser continuation
line. krikri carries the native list as a JSON array on the plugin wire;
`BasePlugin` demotes that to JSON text for legacy string consumers, and
`yum_repository` split that text on commas, writing a literal
`baseurl = ["https://...", ...]` into the .repo file. dnf then failed
`Install RabbitMQ and dependencies` with "Failed to download metadata for
repo 'modern-erlang'".

## The case

The role's `Configure Erlang/RabbitMQ yum repositories` task YAML with the
two repositories shown in the round diff, adapted to localhost with
`reposdir` inside the scratch tree, followed by `cat` + `debug` so the
generated file bytes are pinned in the transcript. `expected.out` is real
ansible-playbook 2.21.6's transcript.
