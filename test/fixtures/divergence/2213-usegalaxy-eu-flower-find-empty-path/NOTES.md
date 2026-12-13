# 2213 - usegalaxy_eu.flower: `find` over an empty `paths:` value

- Issue: https://github.com/weirdbricks/krikri/issues/2213
- Split off as: https://github.com/weirdbricks/krikri/issues/2224 (and the
  misattributed https://github.com/weirdbricks/krikri/issues/2223)
- Role: `usegalaxy_eu.flower` (rocky), round `round29936783`
- Evidence: `logs___1796203491/usegalaxy_eu_flower/compare_cold.diff`

## What diverged

The role checks for an existing app directory before deciding whether to
fail:

```yaml
- name: Check if the app directory exists
  ansible.builtin.find:
    paths: "{{ flower_app_dir }}"
    file_type: directory
  register: appdir
```

`flower_app_dir` defaults to `""`, so the search path is the empty string.
Real `ansible.builtin.find` declares `paths` as
`type='list', elements='path'`: that type conversion splits the value on
commas and KEEPS the blank element, so the module walks one search path,
`''`, which fails `os.path.isdir('')` and is reported as

    [WARNING]: Skipped '' path due to this access issue: '' is not a directory

with `msg: Not all paths examined, check warnings for details`. krikri
dropped blank entries while splitting `paths`, so it searched nothing,
warned nothing and left `msg: All paths examined` - a missing warning line
plus a wrong registered result.

The fix keeps blank entries for `paths` only: `patterns`/`excludes` must
still drop them, since an empty pattern list is what makes real
substitute its `*`/`.*` match-all.

## Case

`playbook.yml` is the role's own task verbatim, over the role's default for
the value it reads. Real find needs no host state here, so it runs
in-process. `expected.out` is `bin/krikri-capture-case`'s capture from
ansible-core 2.21.6.
