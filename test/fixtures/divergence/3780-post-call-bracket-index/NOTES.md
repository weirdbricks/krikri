# 3780 - post-call bracket index misrouted under is test

Issue: https://github.com/weirdbricks/krikri/issues/3780

An is-test operand containing a top-level bracket index after a method call
(`"a.b".split(".")[1] is string`) is evaluated through VariableLookup.resolve.
It routed any top-level `[` after a top-level `(` to resolve_nested, whose
dotted walker cannot parse a bracket suffix, so the operand resolved to nil and
the task was skipped instead of running.
