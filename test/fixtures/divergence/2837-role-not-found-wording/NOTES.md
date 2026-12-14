# #2837 - the role-not-found message's wording against the pinned target

- Issue: https://github.com/weirdbricks/krikri/issues/2837

**What the issue reported.** krikri prints `The role 'x' was not found in:
<paths>`; real (per the report) prints `the role 'x' was not found in <paths>`
- lowercase first letter, no colon before the paths.

**What real 2.21.6 actually prints.** That lowercase, colon-less form is
ansible-core 2.19's wording, and it is what krikri printed until commit
afae0dc9d adopted the 2.21 form (#991). ansible-core 2.21.6's
`RoleDefinition._load_role_path` raises

```python
AnsibleError(f"The role {role_name!r} was not found in: {':'.join(searches)}", obj=self._ds)
```

so the displayed block is `[ERROR]: The role 'x' was not found in: <paths>` -
capital `The`, colon after `in`, collection prefix in front of the search list.
Live-verified against 2.21.6 for every shape the issue names, at default and
`-vvv`: a play's `roles:`, a runtime `include_role:`, a parse-time
`import_role:`, and a collection playbook's missing role (the prefix shape
#2820's own fixture pins). krikri already matched all of them byte for byte, so
no wording change was made; this case pins the pinned-target shape so a future
"fix" cannot adopt the old one.

**The one genuine punctuation gap in this message** is the role NAME's
quoting: real formats it with Python's `repr` (`!r`), so a name holding a
quote or backslash is re-quoted/doubled. That is issue #2837's sibling case,
`2837-role-not-found-quoting`, fixed in `RoleNotFoundMessage`.

**Fixture.** The issue's own repro (`roles: - missing_role`), only adapted to
the corpus harness. The load is refused before any host is contacted, so no
inventory is needed for the shape; one is shipped anyway to keep the
interpreter pinned like the rest of the corpus. `env.txt` silences the
recording box's cryptography DSA import warning - a property of that wheel,
not of the message - and nothing else. `expected.out` is
`bin/krikri-capture-case`'s capture from ansible-core 2.21.6; `exit_code.txt`
pins the refusal's rc=1.
