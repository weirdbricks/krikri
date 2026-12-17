# Issue: https://github.com/weirdbricks/krikri/issues/3000

Validators share `PluginHelpers::ValidateCommand`. Its exec-failure `cmd`
was built by joining argv with spaces, which leaked `--password=sekrit` and
lost Python `shlex.quote` word grouping. AnsibleModule.run_command reports
`_clean_args(args)`: password-like tokens censored and every word quoted with
`shlex.quote`. The expected transcript is captured from ansible-core 2.21.6.
