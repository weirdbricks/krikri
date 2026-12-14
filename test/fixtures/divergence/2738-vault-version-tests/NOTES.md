# #2738 - vault_encrypted accepts a header prefix, and the template-path version test mis-types null operands

- Issue: https://github.com/weirdbricks/krikri/issues/2738
- Class: test-plugin operand typing (`vault_encrypted`, `version`)

**What diverged.** Two Ansible tests read their operand before stringifying
it, and krikri stringified first:

* `vault_encrypted` matched any string with the `$ANSIBLE_VAULT;` prefix, so
  `'$ANSIBLE_VAULT;1.1;AES256;x' is vault_encrypted` answered True where
  ansible-core 2.21.6 answers False. Real only recognizes a complete armored
  envelope, never a bare header or a prefix with trailing garbage.
* The `version` test checks `if not value: raise "Input version value cannot
  be empty"` on the operand itself, and only then hands it to `to_text()`.
  Krikri's krikri-jinja path (the one a `.j2` template file takes) converted
  the operand first, so `none` became the non-empty string `"None"` and fell
  through to the comparator, failing with `Version comparison failed: '<' not
  supported between instances of 'str' and 'int'` instead of the empty-input
  refusal. The task-argument shape already had the right reason.

`{'a': 1} is version('1')` fails with the comparison error in both shapes,
because a non-empty container is truthy and its Python `str()` repr feeds
mixed string/int LooseVersion components.

**Fix.** `Krikri::Vault.encrypted?` full-matches the envelope (header line,
then hex body only) instead of prefix-matching, and the krikri-jinja `version`
test applies Python truthiness to the operand and to the version parameter
before converting them to text.

**This case.** The issue's three triggers as `debug:` task arguments plus the
same expressions in `.j2` template files, so both typing paths are pinned,
with the bare-header and bare-prefix controls proving the envelope match is
full rather than a looser prefix. `expected.out` was captured from real
ansible-core 2.21.6 via `bin/krikri-capture-case`.

Not covered here: real 2.21.6's `vault_encrypted` answers from lazy-vault
provenance (only a value decrypted from a `!vault` blob is True, so even a
well-formed ciphertext in a plain string is False), while krikri has no tag
model and keeps answering from content. That broader gap is separate from the
malformed-envelope divergence this case pins.
