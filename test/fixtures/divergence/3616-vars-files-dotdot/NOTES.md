# #3616 - relative vars_files containing .. uses unnormalized <playdir>/vars/../ path

- Issue: https://github.com/weirdbricks/krikri/issues/3616


Real checks os.path.exists on the unnormalized join `<playdir>/vars/../3616-relative-escape.yml`;
with no `vars/` directory that fails, and the fallback `<playdir>/../3616-relative-escape.yml`
points outside the playbook tree. krikri's expand_path collapsed `vars/..` and wrongly loaded
the same-named file in the playbook directory.
