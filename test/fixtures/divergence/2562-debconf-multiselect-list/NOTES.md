# #2562 - debconf `value:` list under `vtype: multiselect`

- Issue: https://github.com/weirdbricks/krikri/issues/2562
- Class: output and state gap (changed/unchanged, `current`/`previous`/`diff`, and the stored selection)

**What diverged.** debconf's `value:` is `type: raw`; since Ansible 2.17 a
list is accepted with `vtype: multiselect`, and real keeps it a Python
list: it sorts the members when the question already exists, compares
them against the stored value split on commas, and only joins with `", "`
in the write branch. krikri comma-joined the list on the parameter wire,
so a second seeding with the same members in another order reported
`changed` where real reported `ok`, and even the first write stored
`alpha,beta` instead of `alpha, beta`. A whole-span-templated list was
worse: it arrived as a native array and krikri crashed with
`sequence item 3: expected str instance, list found`.

The check-mode task also pins a second get_selections/changed exit
detail: for a question debconf-show did NOT know, real keeps the FULL
current selection map in `previous`/`diff.before` (plus the new question
as ""), while narrowing to the one question only when it did know it.
krikri narrowed in both cases, so a new question on an already-seeded
package lost every other selection from the diff.

**Fixture.** The module's own documented list form, against stand-in
debconf clients on `pathbin/` (`PATH` is the module process's own
environment) so the replay never reads or writes the host's debconf
database. `--diff` exposes the written value and the check-mode array
shape.
