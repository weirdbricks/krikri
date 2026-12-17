# Issue #3012

- Issue: https://github.com/weirdbricks/krikri/issues/3012
- Role: wayofdev.homebrew (round round29958527)
- What diverged: in check mode the role's `Homebrew | Install | Get latest
  release from json array` task failed in krikri with "No filter named
  'community.general.version_sort'." while real ansible-playbook, which has
  the community.general collection installed, reached the template's runtime
  failure `object of type 'dict' has no attribute 'json'`.
- Fix: implement the `community.general.version_sort` filter (LooseVersion
  sort, reverse=) in both evaluators' shared FilterCore.
