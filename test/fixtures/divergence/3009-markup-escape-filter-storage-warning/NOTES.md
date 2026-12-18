# #3009 - Markup from escape filter misses variable-storage warning

- Issue: https://github.com/weirdbricks/krikri/issues/3009
- Role: juju4.semaphoreui (ubuntu), round round29958616
- Class: output gap - cold PLAY RECAP bytes differ.

## What diverged

The role's failing task sets a fact from
`lookup('community.general.random_string', ...) | escape`. Jinja2's
`escape` filter returns a `Markup` string, and ansible's variable storage
warns whenever a task param still holds a `Markup`, converting it to `str`
and printing the warning with an Origin block at the value token. krikri's
text-level storage check only recognized `safe` as a Markup-producing
filter, so it emitted no warning.

## The case

The failing task YAML verbatim, with the role's `secretlength`/
`secretbase64` vars; the random secret is no_log'd and never printed.
`expected.out` is real ansible-playbook 2.21.6's transcript.
