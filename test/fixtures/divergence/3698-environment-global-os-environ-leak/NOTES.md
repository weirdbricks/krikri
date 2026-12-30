# 3698: `environment` magic variable leaked controller os.environ

Issue: https://github.com/weirdbricks/krikri/issues/3698

The variable_substitutor's parsed-template render injected the controller
process's entire environment (`ENV`) as a Jinja global named `environment`,
so any block-tag render leaked controller variables (pinned as
KRIKRI_3698_ENV_PROBE in env.txt) and clobbered the task's own `environment:`
keyword. Real ansible-core 2.21.6 sets `all_vars['environment']` to
`task.environment` (a list of dicts, empty when unset); the template and
debug block tags both render `[{'FOO': 'bar'}]` for the task keyword and
`[]` without one.
