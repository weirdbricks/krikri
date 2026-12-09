# #2470 - systemli.apache24 prints a phantom `omit` loop iteration

- Issue: https://github.com/weirdbricks/krikri/issues/2470
- Role: `systemli.apache24` (round round29946704, cold and warm, ubuntu)
- Class: behavioural bug - one extra `ok: [host] => (item=...)` line per loop

**What diverged.** `tasks/main.yml` disables the mpm modules the role is not
configured for by building a literal `with_items:` list with one computed
entry per mpm:

```yaml
  with_items:
    - "{{ 'mpm_event' if apache24_mpm != 'event' else omit }}"
    - "{{ 'mpm_prefork' if apache24_mpm != 'prefork' else omit }}"
    - "{{ 'mpm_worker' if apache24_mpm != 'worker' else omit }}"
```

With the role default `apache24_mpm: event` the first entry renders to
`omit`. Ansible's templar drops an `Omit` value out of the container holding
it during template finalization (`_finalize_template_result`), so real
iterates two items and prints two `ok:` lines. krikri kept the marker as the
item value and printed a third `ok: ... (item=__crystal_ansible_omit__)`
line in both the `Disable unused mpm modules` and `Disable unused mpm module
config` tasks.

**Fix.** `TaskExecutor#render_loop_items_strict_or_raise` drops an item whose
render is the omit sentinel (the loop source list is the container real's
finalizer prunes), and `deep_render_item`'s Array branch drops an omit
member from a nested list item, matching its Hash branch's existing key drop
(issue #664). Both shapes were live-verified against ansible-core 2.21.6:
`loop: [["{{ 'a' if false else omit }}", "b"]]` iterates `['b']`, and a list
variable holding an omit member iterates only the other elements.

**Case.** The two tasks copied verbatim, with the role default inlined and
the `/etc/apache2/mods-enabled` destination pointed at the case's scratch
tree (nothing needs root, and `state: absent` touches no system state).
