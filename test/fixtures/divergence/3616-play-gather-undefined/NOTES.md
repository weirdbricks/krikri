# #3616 - undefined variable in templated play gather keyword refuses the play

- Issue: https://github.com/weirdbricks/krikri/issues/3616


Real post-validates the gather keywords at play start (before the PLAY banner, rc=4)
and reports `Error processing keyword 'gather_subset': 'nope' is undefined` with the
keyword value's Origin.
