# wittdennis.install_caddy: Delete Caddy downloads handler's loop item label

- issue: https://github.com/weirdbricks/krikri/issues/2276
- role: wittdennis.install_caddy (v1.3.8)
- round dir: `logs___1796291585/wittdennis_install_caddy` (round 29938230, rocky, krikri 0.9.3420 at commit 68514b5186b1)
- phase: cold, "block 17 RUNNING HANDLER [wittdennis.install_caddy : Delete Caddy downloads]"

## What diverged

The role's handler deletes its downloads with a static `loop:` list whose
entries are templates of a role variable:

```yaml
- name: Delete Caddy downloads
  ansible.builtin.file:
    path: "{{ item }}"
    state: absent
  loop:
    - "{{ install_caddy_home }}/caddy"
    - "{{ install_caddy_home }}/caddy.tar.gz"
```

Real ansible templates each loop item before binding it, so the played
`install_caddy_home: "~"` shows as `(item=~/caddy)`. krikri's handler path
resolved the loop source but only ever rendered the individual items inside
its `with_items:`-flatten branch, so a plain `loop:` list bound the raw
source text and printed `(item={{ install_caddy_home }}/caddy)` - and, as
item rendering is also what the module's own `path:` came from, the raw text
rode into the task params' second render as well. `execute_handler_internal`
now runs the same strict loop-item render pass a regular task does
(`render_loop_items_strict_or_raise`), including its failure shape: an
unrenderable item fails the handler with the task loop-error chain
("Task failed: ..." plus the caused-by Origin at the item) instead of the
generic action-failure block.

## The case

The handler is copied verbatim from the role; only its trigger is adapted -
the round reached it through "Copy Caddy binary", the case notifies it from a
`debug` task with `changed_when: true`. `install_caddy_home: "~"` is the
round's play value. The transcript is the handler's two `ok:` item lines
with the rendered `~/caddy` / `~/caddy.tar.gz` paths, captured from real
ansible-core 2.21.6 with `bin/krikri-capture-case`.
