# #2949 - an `!unsafe`-tagged conditional is refused as an untrusted expression

- Issue: https://github.com/weirdbricks/krikri/issues/2949
- Modules: `ansible.builtin.debug`
- Class: behaviour (tier 1: a task real refuses to run executes here)

**What diverged.** ansible-core's templating trust check refuses to evaluate
any expression whose source string does not carry the `TrustedAsTemplate` tag,
and a YAML `!unsafe` scalar is exactly such untrusted text: `when: !unsafe
"{{ qv }}"` fails the task with "Encountered untrusted template or expression."
krikri rendered the conditional (emitting the `{{ }}`-in-conditional
deprecation) and then evaluated the rendered text, turning a security refusal
into a normal conditional result. The same tag on `changed_when:`,
`failed_when:`, `until:` and `assert: that:` was evaluated as trusted code.

**Why.** The when:/until:/changed_when:/failed_when: evaluators and assert's
`that:` now consult the unsafe registry for a string scalar tagged under that
clause's own keyword and raise the templating trust refusal before rendering
or evaluating anything, matching ansible-core's pre-compile trust check. A
`!unsafe` scalar with a native non-string type keeps the ordinary bool/non-string
conditional paths, and an untagged conditional that merely spells the same
text as an `!unsafe` variable stays trusted.

**Fixture.** The reporter's own playbook, adapted only to run against
localhost; `expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`.

The check sees only a clause's text and keyword, so a text the author also
wrote untagged under a conditional keyword is evaluated: refusing it would
fail a trusted `when:` because of an unrelated task. A statically imported
file is pre-scanned like every other source.
