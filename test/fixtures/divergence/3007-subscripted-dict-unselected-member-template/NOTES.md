# #3007 - subscripting a dict renders only the selected member

- Issue: https://github.com/weirdbricks/krikri/issues/3007
- Role: andrewrothstein.gcloud (symptom, #3004 shape)
- Class: template file output carries a spurious INJECT_FACTS_AS_VARS
  deprecation for an unselected sibling member.

## What diverged

`p_by_persona[sys_key]` selects `sys`, but krikri eagerly rendered the whole
`p_by_persona` dict - running the unselected `usr` member's template. In a
template file that fact read was reported by krikri as an
INJECT_FACTS_AS_VARS deprecation where real ansible renders only the selected
member and prints nothing.

## The case

The issue's role shape verbatim (defaults selects `sys`, vars chains `p` into
`b`, template prints `b`), with the template destination pointed into the case
scratch tree so it runs unprivileged on localhost. `expected.out` is real
ansible-playbook 2.21.6's transcript.
