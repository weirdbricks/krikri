# #3496 - a failing templated item of a notify: list fails the task with the item's own Origin

- Issue: https://github.com/weirdbricks/krikri/issues/3496
- Class: output gap (render_notify_names swallowed the filter failure and notified the raw text)

**What diverged.** In `notify: ["restart web", "restart {{ 'web' | nosuchfilter }}"]` the second element has an unknown filter. Real fails the task at post-validation with "Error processing keyword 'notify': Syntax error in template: No filter named 'nosuchfilter'." and a three-link [ERROR] chain: the keyword value's `[`, then the failing element's own quote. Krikri looked the raw text up as a handler and failed with "handler not found".

**Fixture.** `expected.out` captured from pinned ansible-core 2.21.6 with bin/krikri-capture-case.
