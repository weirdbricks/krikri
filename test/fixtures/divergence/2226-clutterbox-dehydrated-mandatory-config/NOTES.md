# #2226 - clutterbox.dehydrated: mandatory's failure text inside a .j2 template

- Issue: https://github.com/weirdbricks/krikri/issues/2226
- Role: `clutterbox.dehydrated` (round `logs___1796217467`, cold + warm)
- Class: output gap (the task's error text and its cause)

**What diverged.** The role's `templates/config.j2` renders
`CONTACT_EMAIL="{{ dehydrated_contactemail | mandatory }}"`, and the role
never defaults `dehydrated_contactemail`. Real fails the task with
`[ERROR]: Task failed: The filter plugin 'ansible.builtin.mandatory' failed:
Mandatory variable 'dehydrated_contactemail' not defined.` and repeats that
same wrapped text under `<<< caused by >>>`; krikri printed the bare
`'dehydrated_contactemail' is undefined` in both places.

**Why krikri had it wrong.** `mandatory` was registered as a JSON-level
filter, and the JSON conversion finalizes a strict undefined into
`'x' is undefined` before the filter body can run - so in a `.j2` render the
filter could never see the undefined value real hands it (a bare-name task
parameter went through the hand-rolled evaluator's own wrapper, which is why
that path was already right). The filter is now a native one: a strict
undefined raises the engine's plugin wrapper with mandatory's own text, its
`msg` argument verbatim when given (live-verified vs 2.21.6), and a DEFINED
null still passes through and renders empty (issue #132).

**Fixture.** The failing task is copied verbatim with the role's real
`templates/config.j2` and `defaults/main.yml`. The apt/git/file tasks above
it install dehydrated and are dropped: the render fails before anything else
could run. `expected.out` was captured with `bin/krikri-capture-case` from
real ansible-core 2.21.6, and the failure happens before the template is
written, so no root access or installed dehydrated is needed.
