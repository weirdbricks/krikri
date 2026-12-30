Issue: https://github.com/weirdbricks/krikri/issues/3741

The template action plugin parsed trim_blocks/lstrip_blocks with a
hand-rolled true? that accepted only the exact downcased strings
true/yes/1/on, unlike Ansible's boolean(value, strict=False). `" y "`
therefore rendered untrimmed on krikri, leaving the leading newline that
real ansible-core 2.21.6 trims.
