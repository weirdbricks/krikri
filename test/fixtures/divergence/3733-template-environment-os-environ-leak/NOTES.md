# 3733: template action's `environment` var leaked controller os.environ

Issue: https://github.com/weirdbricks/krikri/issues/3733

The template action injected the controller process's entire environment
(`ENV.to_h`) as the template variable `environment`, so a controller secret
(AUDIT_SECRET, pinned in env.txt) was rendered on the target and the task's
own `environment:` keyword was clobbered. Real ansible-core 2.21.6 sets
`all_vars['environment']` to `task.environment` (empty list when unset), so
`environment.AUDIT_SECRET` is undefined and the template prints `MISSING`.
