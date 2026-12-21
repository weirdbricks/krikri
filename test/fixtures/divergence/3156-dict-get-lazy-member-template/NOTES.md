# #3156 - a dict.get() read must not be narrowed away by another read of the dict

- Issue: https://github.com/weirdbricks/krikri/issues/3156
- Role: philnewm.gnome (round round29964378)
- Class: template output carries an unrendered nested template; the role's
  dconf update handler then fails on the invalid value.

## What diverged

`gnome_base_settings.dconf_default | combine(gnome_base_settings.get(
gnome_major_version, ...))` reads the same dict both by attribute and
through `.get()`. The static read-path walk kept only the attribute path
and dropped the `.get()` receiver, so the selected GNOME 42 member's own
`{{ gnome_touchpad_pointer_speed }}` template stayed raw in the rendered
dconf file where real ansible rendered `0`.

## The case

The role's failing template task and `gnome-base.j2` verbatim, with the
dconf defaults trimmed to the versions needed to select the GNOME 42
member, and the destination pointed into the case scratch tree. The
rendered file is printed with `debug`/`lookup('file')` so the transcript
pins the content difference. `expected.out` is real ansible-playbook
2.21.6's transcript.
