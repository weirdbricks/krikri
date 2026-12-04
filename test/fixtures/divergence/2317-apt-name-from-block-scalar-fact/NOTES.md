# 2317 - apt got a block-scalar fact's repr text instead of the list

- Issue: https://github.com/weirdbricks/krikri/issues/2317
- Role: `gwerlas.system` (ubuntu), round round29939603
- Task: `APT - Install` (tasks/packages/apt/install.yml:1)

## What diverged

`tasks/facts.yml` builds the role's package list as a `|` block scalar:

```yaml
system_packages: |
  {{
    ( ... ) | flatten | sort | unique
  }}
```

so the fact's raw value is a multi-line `{{ ... }}` **ending in a newline**.
Jinja's lexer drops exactly one trailing newline sequence from the template
source before parsing (`keep_trailing_newline` defaults to false and
ansible-core never turns it on), so to Ansible that template's whole AST is
still ONE output node and the fact is the real list.

This engine's whole-span verdict demanded the raw text with no surrounding
whitespace at all, so the newline made it "mixed text": the fact was stored
as the joined STRING `"['acl', 'apparmor', ...]"`. The next task,
`apt: name: "{{ system_packages }}"`, then looked up a package named `'['acl'`,
which carries a `[` and so goes through apt.py's fnmatch expansion:

```
fatal: [testhost]: FAILED! => {"changed": false, "msg": "No package(s) matching '['acl'' available"}
```

Real ansible installed the packages (`changed`), and the divergent run stopped
there - exit code 2 against ansible's 0 - skipping the remaining third of the
role (packages after-install, services, reboot, networks, storages...).

## What this case pins

The `APT - Install` task as the role writes it (reduced to `bash` + `dpkg`,
which every Debian host already has, so no package is actually installed and
the transcript is stable), preceded by the same block-scalar `set_fact` from
`facts.yml`. The role's own next task is left out: it diverges for an
unrelated reason (a `when:` operand chain over a missing `result.stdout`),
which this case must not pin.

`expected.out` is real ansible-core 2.21.6's transcript, captured with
`bin/krikri-capture-case` (never from krikri).
