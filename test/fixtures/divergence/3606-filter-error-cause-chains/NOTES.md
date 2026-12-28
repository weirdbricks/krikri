# #3606 - subelements/comment/rekey filter error chains

- Issue: https://github.com/weirdbricks/krikri/issues/3606
- Task: subelements missing key, comment invalid style, rekey_on_member
  missing key / bogus duplicates, and version pep440 invalid-version errors
- Class: tier 1 behaviour (structured error chain: caused-by stanza, Origin block)

**What diverged.** Real ansible-core 2.21.6 splits these plugin failures into
the outer wrapper plus a caused-by record instead of keeping the detail inline:

- `subelements` missing key: outer `The filter plugin
  'ansible.builtin.subelements' failed.`, caused-by `could not find 'foo' key
  in iterated item {'name': 'a'}` (the raise sits inside `except KeyError`, so
  Display chains its implicit exception context; no Origin block).
- `comment('bogus')`: outer `The filter plugin 'ansible.builtin.comment'
  failed.`, caused-by `Invalid style 'bogus'.` with `Origin: <unknown>` + the
  offending value (`bogus`) + the `Available styles: ...` help paragraph
  (`AnsibleTemplatePluginError(message, help_text, obj=style)`).
- `rekey_on_member` missing key: outer `The filter plugin
  'ansible.builtin.rekey_on_member' failed.`, caused-by `Key 'b' was not
  found.` with `Origin: <unknown>` + the offending item (`{'a': 1}`), because
  ansible raises it with `obj=item`.
- `rekey_on_member` bogus duplicates: raised directly with no `obj`/help or
  context, so it stays inline on the wrapper line (pinned alongside the missing
  key to guard against over-splitting).
- `version` test with `version_type='pep440'` and an invalid version: splits to
  `The test plugin 'ansible.builtin.version' failed.` + caused-by `Version
  comparison failed: Invalid version: 'not-a-version'` (detail alone, no
  Origin block) — already matching, pinned here with the filter cases.

krikri previously kept full detail inline and omitted the caused-by records.
