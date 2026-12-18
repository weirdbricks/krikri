# Issue #3017 - l3d.i3wm: looped inner tasks lose the looped include item's fact tag

- Issue: https://github.com/weirdbricks/krikri/issues/3017
- Role: `l3d.i3wm` (ubuntu), installed from galaxy at 2.2.4
- Class: output gap (missing INJECT_FACTS_AS_VARS blocks for inner looped tasks)

## What diverged

`tasks/main.yml` includes `tasks/config.yml` in a loop over `i3wm_user_list`
(`loop: "{{ i3wm_user_list | flatten(1) }}"`, `loop_var: i3wm_usr`), where the
default `user` leaf is `"{{ ansible_user_id }}"`. Inside `config.yml`, a task
that has its OWN `loop:` (`Copy i3blocks config`) reads `i3wm_usr.user` for its
`owner:` and `group:`. The inner loop pushed a new loop-item fact state above
the inherited include state, so the inner state's lookups only saw the inner
loop variable and the reads of `i3wm_usr.user` printed no deprecation block.

## Case

The role's defaults entry, looped include, and the two `config.yml` tasks that
touch `i3wm_usr.user` (`Create directory ~/.config/i3blocks/` and the looped
`Copy i3blocks config`), with `become` removed so localhost can run them and
dummy i3blocks files. `expected.out` was captured with `bin/krikri-capture-case`
from ansible-core 2.21.6.
