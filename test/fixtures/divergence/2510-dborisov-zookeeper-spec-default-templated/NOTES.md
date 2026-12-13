# #2510 - dborisov.zookeeper: argument_spec defaults arrive templated

- Issue: https://github.com/weirdbricks/krikri/issues/2510
- Role: `dborisov.zookeeper` 2.0.0 (ubuntu, round29948712,
  `logs___1796922416/dborisov_zookeeper`)
- Task: `Validating arguments against arg spec 'main'` (the task ansible
  auto-inserts for a role that ships `meta/argument_specs.yml`)
- Class: output gap - same failure, different spec in the fatal dump

## What diverged

The role's `meta/argument_specs.yml` gives two options a templated default:

```yaml
zookeeper_distro_file:
  default: "apache-zookeeper-{{ zookeeper_version }}-bin.tar.gz"
zookeeper_distro_url:
  default: "https://archive.apache.org/dist/zookeeper/zookeeper-{{ zookeeper_version }}/{{ zookeeper_distro_file }}"
```

`zookeeper_id` (required) is not defined, so the validation task fails in both
engines with `missing required arguments: zookeeper_id`. Real ansible templates
the whole `argument_spec` while post-validating the synthesized task's args, so
its `argument_spec_data` dump and its `[ERROR]` action repr carry the RESOLVED
values (`apache-zookeeper-3.8.4-bin.tar.gz`, and the URL with `zookeeper_version`
and `zookeeper_distro_file` both resolved through that already-templated
default); krikri only rendered a top-level `default:` for its own validation
decision and echoed the raw spec, so its dump kept `{{ zookeeper_version }}`.
`zookeeper_ssl_dir` (`"{{ zookeeper_conf_dir }}/ssl"`) and the nested
`zookeeper_java_env` dict default diverged the same way.

## Corpus fit

The role's real `meta/argument_specs.yml` and `defaults/main.yml` are verbatim;
the role's own tasks install packages and configure a service, which is
real-host work the round already covers and which never runs here because
validation fails first, so they are replaced by one debug task like the
sibling argument-spec cases.

`expected.out` is real ansible-core 2.21.6's transcript, captured with
`bin/krikri-capture-case test/fixtures/divergence/2510-dborisov-zookeeper-spec-default-templated`,
never from krikri's own output.
