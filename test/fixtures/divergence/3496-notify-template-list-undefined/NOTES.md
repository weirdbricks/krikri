# #3496 - a notify: template that yields a list fails the whole value when one element is undefined

- Issue: https://github.com/weirdbricks/krikri/issues/3496
- Class: output gap (the whole-template list render failed silently and the raw text was notified)

**What diverged.** `notify: "{{ ['restart web', restart_target] }}"` with `restart_target` undefined. Real renders the whole value strictly and fails the task with "Error processing keyword 'notify': 'restart_target' is undefined" (two-link chain at the value, changed: false). Krikri fell back to the raw text and reported "handler not found".

**Fixture.** `expected.out` captured from pinned ansible-core 2.21.6 with bin/krikri-capture-case.
