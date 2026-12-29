# #3614 - loop_control.label filter failure warning carries the cause chain

- Issue: https://github.com/weirdbricks/krikri/issues/3614

Real prints Display.error_as_warning's full block: the head line with the
full exception detail, a blank line, the wrapper line at the label value
Origin, then `<<< caused by >>>` with the plugin's chained cause. The
emitter now builds that ErrorBlock chain (PluginFailure.split_chain plus
the exception's own cause_text) instead of a single warning line.
