# #2049 - kpg: `template:` runs a lookup held by a play variable it never reads

- Issue: https://github.com/weirdbricks/krikri/issues/2049
- Playbook: `000026-multi-template-happy` (krikri-playbook-generator), task
  `Template #26.0`
- Class: happy path; the engines printed the same output but left their
  hosts in different states.

**What diverged.** Only the host state: on krikri's host the round's extra
file `/tmp/kpg-work/lookup-sideeffect.txt` existed (the `kpg_sideeffect`
lookup plugin writes it) and on real ansible's host it did not. The play
aborted at its handler before the play that reads `kpg_lookup_value` ever
ran, so real never touched the variable.

**Why.** `template:`'s action plugin pre-rendered the whole variable scope
up front (`prepare_template_vars_json`), while ansible-core templates a
variable's value only where the template USES it. An unresolvable lookup in
an unread value was already invisible (issues #1531/#1619 defer those), but
a lookup that resolves was actually EXECUTED by that pre-render. krikri now
prepares only the names the template can read (the parsed file's own AST
names, falling back to the whole scope when it includes/imports/extends
another file or reads the `vars` dict), so an unread value keeps its text
verbatim and its lookup never runs.

**Fixture.** The issue's `Template #26.0` with the round's loop/delegation
and unrelated play vars dropped, its play var holding a `pipe` lookup that
writes a file instead of the round's python plugin (same controller-side
side effect, no plugin install needed). The stat/debug pair after the
template makes the state finding visible in the transcript: real reports
`lookup side effect: False`.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.
