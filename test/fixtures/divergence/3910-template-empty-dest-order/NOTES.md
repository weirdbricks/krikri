# #3910 - template's empty dest is checked after the search and render

- Issue: https://github.com/weirdbricks/krikri/issues/3910
- Class: action-plugin check ordering

## What diverged

`ansible.builtin.template` with `dest: ""` passed template.py's own
`source is None or dest is None` check, so real searched for the source
(and, when found, rendered it) before the delegated copy action rejected
the empty dest with `dest is required` (copy.py:444). krikri's pre-action
argspec validator rejected the empty dest before the search, reporting
`dest is required` where real reports the missing-template error.

## Fix

The empty-dest check moved from `ArgspecValidator#template_action_failure`
to `TemplateActionPlugin#execute`, after the source search/render and the
output_encoding handling, matching the copy action's ordering (and running
before the src/content mutex, as copy.py's `elif` chain does).

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.
