# 3618 - invalid task `args` keyword value

- Issue: https://github.com/weirdbricks/krikri/issues/3618
- Class: parser / ModuleArgsParser task args keyword validation

## What diverged

A non-mapping, non-template task `args:` value was silently ignored by
krikri. Real ModuleArgsParser raises a parser error (rc=4):
"The value of the task `args` keyword is invalid." with Origin at the args
value and the help text "A mapping or template which resolves to a mapping is
required." krikri now validates the keyword for every task shape.
