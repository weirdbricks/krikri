# #2511 - diodonfrost.ssh_hardening: sshd_config.j2's `is version(...)` test

- issue: #2511 (https://github.com/weirdbricks/krikri/issues/2511)
- role: diodonfrost.ssh_hardening (rocky, round
  `logs___1796922416/diodonfrost_ssh_hardening`)
- phase: cold and warm (both `compare_cold.diff` / `compare_warm.diff`)
- task: `roles/diodonfrost.ssh_hardening/tasks/sshd.yml:11`
  (`Configfile openssh-server`)
- divergence: both engines fail the task, with different wording:
  ansible `Task failed: The test plugin 'ansible.builtin.version' failed:
  Version comparison failed: '<' not supported between instances of 'str'
  and 'int'` (crash shape: two `<<< caused by >>>` stanzas, the first the
  plugin wrapper pinned at the template FILE, the second the wrapper's own
  cause with no Origin); krikri `Task failed: Failed to render template:
  line 0: The test plugin 'ansible.builtin.version' failed: Version
  comparison failed: ...` in a single dissolved stanza.

## What diverged

The role registers `openssh_version` from `ssh -V 2>&1 | sed -r ...`; the
value this case pins is the banner the round's host left un-stripped, whose
leading word makes LooseVersion compare a `str` against the operator's
`'7.5'` (`int`). Python raises inside the version test, Ansible's Jinja
layer lets the plugin's exception unwind out of the template action plugin
UNCAUGHT, and the task prints the crash shape.

Krikri's engine raises the same failure (wrapped by `PluginFailure.message`
into the identical `The test plugin '...' failed: ...` text), but the
template action plugin did not recognize a test-plugin failure at all, so
it fell through to its generic `Failed to render template: line 0: ...`
wording - losing the crash shape, both caused-by stanzas, and the fatal
`msg`'s wording.

## Corpus fit

`expected.out` is the full transcript of this case's `playbook.yml`,
captured from pinned real ansible-core 2.21.6 with
`bin/krikri-capture-case test/fixtures/divergence/2511-diodonfrost-ssh-hardening-version-test-template`.

`playbook.yml` is the round's task copied verbatim (`notify:` dropped with
the handler it would have called - the render fails long before any change
could notify it) with the role defaults the template reads before that line
pinned inline, and `templates/sshd_config.j2` is the role's own template,
byte for byte. The `owner:`/`group:`/`dest:` values never come into play:
the render fails on the controller before anything is written.
