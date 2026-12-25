# #3434 - a meta/main.yml that is a list, under a static import_role

- Issue: https://github.com/weirdbricks/krikri/issues/3434
- Role shape: `m_list` whose meta/main.yml is a YAML list
- Reached through `import_role: name: m_list` (a static import)

**What diverged.** Krikri read the list as a meta with no keys and ran the role
(rc=0). Real ansible refuses the role's meta at load time: "the 'meta/main.yml' for
role m_list is not a dictionary", rc=4, no Origin, no PLAY banner.

**Fix.** `meta_mapping` refuses any non-nil, non-mapping meta document with that
message, through the generic RoleInclude refusal (rc=4).
