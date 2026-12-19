# #3095 - argument-spec error Origins drop when option keys carry YAML anchors

- Issue: https://github.com/weirdbricks/krikri/issues/3095
- Role: pluggero.app_compose
- Class: tier-2 structured output (missing `Origin:` context in a fatal task error chain)

The role's `meta/argument_specs.yml` puts YAML anchors (`&app_compose_app_name`,
`&app_compose_dir`) on both option key lines. ansible-core still places the
argument_spec resolution error at the first option's key line and the undefined
variable cause at the failing option's `default:` value token. krikri's spec
position lookup rejected any key line whose remainder after `:` was not empty
or a comment, so both Origins were omitted.
