# billyrayvalentine.squid: Install squid.conf

Extracted by hand from the divergent round that filed the issue, so the repro
replays as a test instead of living in an open issue.

- issue: #2467
- role: billyrayvalentine.squid (0.9.4)
- round dir: /home/labros/git_work/krikri-role-tester/logs___1796798781/billyrayvalentine_squid
- phase: cold and warm (block 6)
- task: Install squid.conf
- divergence: bytes differ (727 B ansible, 733 B krikri)
- first differing line:

  ```
  ansible: [ERROR]: Task failed: Syntax error in template: TemplateOverrides.trim_blocks must be <class 'bool'> instead of <class 'str'>
  krikri:  [ERROR]: Task failed: Syntax error in template: TemplateOverrides.lstrip_blocks must be <class 'bool'> instead of <class 'str'>
  ```

- round versions: krikri 0.9.3567, ansible-playbook [core 2.21.6]

## Why it diverged

The role's `templates/squid.conf.j2` opens with

    #jinja2: lstrip_blocks: "True (or False)", trim_blocks: "True (or False)"

Both values are strings where TemplateOverrides wants bools, so both fail.
Ansible `ast.literal_eval`s every pair as it reads the line and then builds
the TemplateOverrides dataclass, whose post-init validation walks the FIELDS
in declaration order - `trim_blocks` before `lstrip_blocks` - regardless of
the header's own order. krikri validated each value while parsing it, so it
named whichever key the header listed first (`lstrip_blocks` here).

## Corpus fit

`templates/squid.conf.j2` is the role's own template, verbatim. The play
adapts the role's task to localhost: `dest` points into the case's scratch
dir instead of `/etc/squid/squid.conf`, and `owner`/`group`/`validate`/
`notify` are dropped since the template never renders (the directive fails
first), so no root access, squid binary or handler is needed.

`expected.out` was captured with the checkout's capture tool from real
ansible-core 2.21.6 (never from krikri):

    bin/krikri-capture-case test/fixtures/divergence/2467-billyrayvalentine-squid-install-squid-conf
