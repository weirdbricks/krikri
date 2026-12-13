# accelize.linux_kernel: an `omit` filter argument reached the plugin as a string

- issue: #2282
- role: accelize.linux_kernel
- round dir: logs___1796311735/accelize_linux_kernel (round 29938622)
- phase: cold and warm (block 8)
- task: Set target kernel version
- round versions: krikri 0.9.3430 (debug), ansible-playbook [core 2.21.6]

## Divergence

`tasks/debian.yml` calls the role's own `filter_plugins/main.py`:

    set_fact: _kernel="{{ apt_kernel_list |
                         deb_kernel(kernel_version, ansible_kernel,
                         kernel_variant | default(omit)) }}"

`kernel_variant` is undefined, so the third argument is ansible's `omit`
magic variable. ansible-core 2.19+ no longer spells `omit` as the
`__omit_place_holder__<hash>` string it used to: a Jinja plugin receives an
`_OmitType` singleton (`ansible/_internal/_templating/_utils.py`), an opaque
truthy object with no attributes and `repr` `<<Omit>>`. `deb_kernel` still
tests `variant.startswith("__omit_place_holder__")`, so real 2.21.6 fails the
task:

    The filter plugin 'deb_kernel' failed: '_OmitType' object has no attribute 'startswith'

krikri shipped its own `omit` marker (`Krikri::OMIT_SENTINEL`) through the
JSON wire to the plugin as a plain string. The filter's `startswith` check
therefore returned False, the variant became `-__crystal_ansible_omit__`, no
`Package: linux-headers-…` line matched, and the task failed with a
completely different message:

    The filter plugin 'deb_kernel' failed: No kernel matching to "". Current version: 6.8.0-147. Available kernel versions: 

## Fix

`PythonFilterRunner` now sends the marker in its wrapper request
(`"omit"`), and the wrapper swaps it for a local replica of `_OmitType`
(same class name, `repr` `<<Omit>>`, no attributes) before calling the
plugin - containers included. The constant itself moved to
`param_sentinels.cr`, the leaf file the runner can require without pulling
the whole substitutor in.

## Corpus fit

`playbook.yml` is the round's failing task verbatim, with the two results it
reads (`apt_kernel_list`, `ansible_kernel`) supplied as play vars instead of
the `apt-cache showpkg` / `dpkg -l` commands that produced them on the real
host. `filter_plugins/main.py` is the role's own file, unmodified.

Verified against real ansible-core 2.21.6 from a real login shell too: with
`ansible_kernel` left as the box's own kernel the role's filter dies at a
different line (`'NoneType' object has no attribute 'groups'`), so the case
pins the 6.8.0-147-generic value the round saw - both engines produce that
transcript byte for byte as well.
