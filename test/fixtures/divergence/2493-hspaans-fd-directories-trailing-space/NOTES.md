# #2493 - hspaans.fd: a with_items entry with a trailing space stops being a list

- Issue: https://github.com/weirdbricks/krikri/issues/2493
- Role: `hspaans.fd` (ubuntu)
- Class: behavioural - exit code and task result differ (ansible failed=1,
  krikri skipped the task).

## What diverged

`roles/hspaans.fd/tasks/main.yml`:

```yaml
- name: Setting up directories
  ansible.builtin.file:
    path: "{{ item.path }}"
    state: directory
    owner: "{{ item.owner | default('root') }}"
    group: "{{ item.group | default('root') }}"
    mode: "{{ item.mode | default('0755') }}"
  with_items:
    - "{{ fd_directories }} "
```

`fd_directories` is the role's own empty list. Real ansible iterates ONCE, with
`item` the STRING `"[] "` - the template's own trailing space is literal text,
so templating the single-element array yields that rendered text rather than
the list - and the module's `path` fails with "object of type 'str' has no
attribute 'path'". krikri stripped the element first, saw one bare `{{ }}`
span, flattened the source to the empty list and reported the task as skipped.

## Why

Two strip-based "the whole value is one `{{ }}` expression" tests treated
surrounding whitespace as if it were not there:

- `PlaybookParser.find_loop_template`'s single-element-array branch (the
  `with_items: ["{{ list }}"]` idiom) resolved `"{{ fd_directories }} "` as a
  whole-list template, so the loop source became `[]` and the task skipped.
- `TaskExecutor#deep_render_item`'s bare-reference branch would have turned the
  literal element back into the list even when it reached the item render.

Both now require the span to be the whole value. Live-verified vs
ansible-core 2.21.6 on this box (`localhost`):

- `with_items: ["{{ one }}"]` (no space) iterates the list's elements;
- `with_items: ["{{ one }} "]`, `[" {{ one }}"]` and `loop: ["{{ one }} "]`
  iterate ONE item, the rendered TEXT (`"['/a'] "`, str);
- a `>`/`>-` block-scalar element stays native (Jinja drops its one trailing
  newline), while a trailing space or tab does not.

## The fix

The whole-value requirement in `find_loop_template` and `deep_render_item`
(`src/krikri/playbook_parser.cr`, `src/krikri/task_executor/executor_task_exec.cr`).

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.
