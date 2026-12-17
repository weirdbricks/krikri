# 2979 - package's name parser skipped comma-split for a non-JSON bracket expression

- Issue: https://github.com/weirdbricks/krikri/issues/2979
- Role: `opsta.host_preparation` (ubuntu), round round29957772
- Task: `Install base packages (Ubuntu/Debian)` (tasks/packages.yml:44)

## What diverged

The role writes the package list as one quoted template scalar:

```yaml
name: "{{ host_preparation_base_packages }} + {{ host_preparation_base_packages_ubuntu }}"
```

so ansible renders two Python list reprs joined by a literal ` + `, a plain
string, and `package`'s list-typed `name` splits it on commas. The first spec
is `['htop'`, which contains `[` and so goes through apt.py's fnmatch
expansion, matching nothing:

```
 real:   No package(s) matching '['htop'' available
 krikri: No package(s) matching '['htop', 'iotop', 'sysstat', 'iftop'] + ['python3-apt', 'aptitude']' available
```

krikri's `package:` name parser tested for a bracket-shaped string, failed to
parse it as JSON, and then treated the whole expression as one atomic package
name (the comma-split branch was an `elsif`). `apt:`'s own parser already
fell through from failed JSON to comma-split; both now share one parser in
`Krikri::AptPackageName#parse_package_name_list`.

## Fixture

The failing task is the role's, with its defaults inlined (the Ubuntu list's
`python3-apt` conditional resolved to its Python 3 value) and `hosts` set to
`localhost`. `state: latest` is the role's own; the task fails during name
resolution before any package install.

`expected.out` is real ansible-core 2.21.6's transcript, captured with
`bin/krikri-capture-case` (never from krikri).
