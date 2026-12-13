# ikke_t.grafana_podman: `Convert container_image_list to new form` skipped

- issue: https://github.com/weirdbricks/krikri/issues/2409
- role: ikke_t.grafana_podman (round `logs___1796556913/ikke_t_grafana_podman`)
  via its dependency `ikke_t.podman_container_systemd`
- phase: cold + warm (`ansible-playbook` vs `krikri-playbook`)
- task: `Convert container_image_list to new form`,
  `roles/ikke_t.podman_container_systemd/tasks/main.yml:97` - a
  `with_items: "{{ container_image_list }}"` loop gated on
  `when: not (container_image_list | selectattr("image", "defined"))`
- divergence: krikri answered that `when:` FALSE, so the loop skipped its only
  item and printed the whole-task `skipping: [testhost]` line, while real runs
  it (`ok: [testhost] => (item=(censored due to no_log))`). The failure then
  cascaded: `Always use internal variable for container_image_list` gated on
  `_container_image_list | length == 0` ran instead of skipping (the conversion
  never populated it), so `_container_image_list` stayed a list of image-name
  STRINGS and the next task's `not (item.image | regex_search('^localhost/.*'))`
  failed krikri with `object of type 'str' has no attribute 'image'` where real
  failed later, at the image pull.

## What diverged

`container_image_list`'s role default is a list of image-name strings, so every
item's `image` ATTRIBUTE is undefined and real Jinja2's `selectattr("image",
"defined")` keeps nothing - an empty list, whose Python `bool()` is False, so
`not (...)` is True and the task runs.

`ConditionalEvaluator#evaluate_truthiness` decided truthiness from
`#evaluate_value`'s own return union, which carries a list only as
`Array(String)` (with no truthiness arm at all, so it fell through to the
unconditional `else -> true`) and carries a Hash not at all (an empty one is
stringified to the text `"{}"`, which the String arm reads as truthy). Every
empty-container RESULT was therefore truthy. The same loss bit a
string-producing filter (`[] | to_json` renders the text `"[]"`, which real
keeps a truthy str) in the opposite direction once the container arm was
added, so that path confirms the result's TYPE structurally before answering.

Both are the "Python truthiness of an empty container" decision, so they are
fixed in that one place rather than at each filter call site.

## The case

`playbook.yml` is the role's own tasks 92-110 verbatim, run against localhost
with the host-mutating tasks before them dropped (this box has no podman
role environment, and the divergence is already complete by task 110). The
closing `debug` stands in for the role's next task, which needs a real host.
`expected.out` is real ansible-playbook 2.21.6's transcript.
