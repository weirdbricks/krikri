# 3420 - a module that only mentions ansible.module_utils was new-style

- Issue: https://github.com/weirdbricks/krikri/issues/3420
- Modules: playbook-local `library/` modules `mention_comment`,
  `mention_string`, `import_nodot` (shebangless) and `real_new` (control)
- Class: behaviour (module style decision and its missing-interpreter failure)

**What diverged.** `PythonModuleRunner.new_style?` matched a substring
(`from ansible.module_utils`, `ansible.module_utils.basic`, `import
ansible.module_utils`) anywhere in the source. A shebangless module whose
comment or string only names the helper package was therefore classified
new-style and ran, where real classifies it old-style and fails with
`module (<name>) is missing interpreter line`. The failure text also
diverged: real's controller-side AnsibleError reads `Task failed: module
(...) is missing interpreter line` with the action-level [ERROR] block,
krikri reported it as a module failure.

**What real does.** The style decision is ansible-core's
`NEW_STYLE_PYTHON_MODULE_RE` (executor/module_common.py), a regex over the
text that needs an import statement on the same line (`from ... import`,
`import ansible.module_utils.<x>`, relative `from ..module_utils ... import`,
the collection forms). A bare mention, a dotless `import ansible.module_utils`
or a helper name in a string does not match.

**Fixture.** The three shebangless mentions must each fail with the
missing-interpreter line; `real_new` (a genuine AnsibleModule import with a
shebang) must still run. `expected.out` was captured from real ansible-core
2.21.6 with `bin/krikri-capture-case`.
