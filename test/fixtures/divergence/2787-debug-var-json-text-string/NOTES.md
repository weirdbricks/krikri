# #2787 - a `var:` text that is valid JSON is misclassified as a native container

- Issue: https://github.com/weirdbricks/krikri/issues/2787

**What diverged.** A quoted YAML string (`var: "[1, 2]"`, `var: "true"`) is a
plain str to Ansible; real evaluates it as a Jinja expression and prints the
resulting list/boolean. krikri's argument-spec check re-sniffed the wire text
with `JSON.parse` and reported the string as a native list/bool, failing
`_check_type_str_no_conversion` before the expression ran.

**Fixture.** The JSON-looking string shapes, plus the genuine YAML containers
(`var: [1, 2]`, `var: []`, `var: 1`, `var: true`) that must keep failing the
argument-spec check with real's `is not a string` wording. `expected.out` is
real ansible-core 2.21.6.
