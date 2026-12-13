# #2536 - seboolean: validation order/wording, bool spellings, library gate

- Issue: https://github.com/weirdbricks/krikri/issues/2536
- Class: output gap (wrong/missing wording for several
  `ansible.posix.seboolean` shapes)

**What diverged.** Live probes against ansible-core 2.21.6 (seboolean is
ansible.posix's module - community.general ships no seboolean and core's
legacy redirect resolves the bare/builtin spellings to ansible.posix)
showed krikri differing from real seboolean on: a bad `state:`/`persistent:`/
`ignore_selinux_state:` value (krikri's short "argument 'x' of type bool
could not be converted to a bool" vs real's check_type_bool wording, with
the valid-booleans enumeration); the `t`/`f` spellings (real accepts them,
krikri rejected them); validation ORDER (real converts every bool during
AnsibleModule construction, in argument_spec declaration order
ignore_selinux_state < persistent < state, before the module body's
library gate - so a bad ignore beats a bad persistent, and any validation
failure beats the missing-library failure; krikri validated state first
and gated before persistent/ignore); and the library-gate message naming
the discovery-ladder interpreter (`/usr/bin/python3.13` here) instead of
the task's pinned `ansible_python_interpreter` (`/usr/bin/python3`, what
real names). A list-valued bool (`state: [a]`) still differs at the
playbook level - the parser's comma-joined list wire reaches the shared
strict-bool validator as text, a wire-format gap shared by every
strict-bool plugin; covered at the raw-wire level by a plain regression
spec instead of this case. The persistent branch's stored-value
comparison, check mode, and the respawn path are likewise covered by
plain regression specs (they need stub selinux/semanage bindings no
in-process corpus case can offer).

**Fixture.** Minimal in-process repro of the shapes above against
localhost; every task registers and dumps its result so the transcript
pins both the [ERROR] chain and the registered shape. `expected.out` was
captured from real ansible-core 2.21.6 via `bin/krikri-capture-case`
with the capture environment pinned in `env.txt` (the 2.1.0 collection
tree real resolves here still imports `to_text` from the deprecated
`_text` path, exactly the release krikri's baked pin models; the
user-site-packages 2.2.2 tree would silently drop those lines). The
int/float `state:` shapes and the registered dumps of the
valid-booleans tasks are left to the plain regression specs: the former
ride the engine-wide native-scalar wire gap above, the latter carry the
per-process frozenset order inside JSON-escaped text where the corpus
normalizer cannot sort it.
