# #3496 - a templated notify: that fails to render fails the task, it is not looked up raw

- Issue: https://github.com/weirdbricks/krikri/issues/3496
- Class: output gap (render_notify_names swallowed the template failure and notified the raw text)

**What diverged.** A `notify:` string with an misspelt variable (`restart {{ service_nmae }}`, for the defined `service_name`) renders the raw text in krikri's notify rendering, which then fails the run with "The requested handler 'restart undefined' was not found". Real post-validates the notify keyword strictly before the module runs: the task fails with "Error processing keyword 'notify': 'service_nmae' is undefined" (two-link [ERROR] chain, `changed: false`, failed=1, no handler lookup, play stops at the task).

**Fixture.** `expected.out` captured from pinned ansible-core 2.21.6 with bin/krikri-capture-case.
