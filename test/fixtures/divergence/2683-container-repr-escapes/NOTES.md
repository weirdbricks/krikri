# #2683 - a container repr escapes control characters in its members

- Issue: https://github.com/weirdbricks/krikri/issues/2683
- Class: final template rendering (Python repr of a container)

Interpolating a container into template text renders Python's `repr`:
`x={{ ['a\nb'] }}` prints `x=['a\nb']` on real ansible-core 2.21.6
(the escape is two characters), while krikri printed the raw newline
inside the quotes.

**Verified against real ansible-playbook 2.21.6** (captured with
`bin/krikri-capture-case`, never from krikri): newline/tab/carriage
return escape as `\n`/`\t`/`\r`, a backslash doubles, a string holding
both quotes escapes the single quote, other control characters escape
as `\xNN`, and a dict key escapes the same way as a value. The
whole-span `ping: data: "{{ nl_list }}"` leg pins the #2674 native-type
path: ping still receives the list and str()-converts it to the same
escaped repr.
