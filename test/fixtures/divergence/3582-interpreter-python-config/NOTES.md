# #3582 - ANSIBLE_PYTHON_INTERPRETER and [defaults] interpreter_python ignored

- Issue: https://github.com/weirdbricks/krikri/issues/3582
- Task: a python module (`library/sysinfo.py`) and its interpreter discovery warning
- Class: tier 1 behaviour (configured interpreter ignored, spurious discovery warning)

**What diverged.** krikri only consulted the `ansible_python_interpreter`
variable, never INTERPRETER_PYTHON's `ANSIBLE_PYTHON_INTERPRETER` env var or
`[defaults] interpreter_python` ini key. With a configured path it still ran
interpreter discovery and printed the discovery warning (and a python module
ran under the discovered interpreter instead of the configured one).

**Fixture.** `env.txt` sets `ANSIBLE_PYTHON_INTERPRETER=/usr/bin/python3` while
the fixture's `ansible.cfg` sets `interpreter_python = auto_silent`, pinning
env over ini (h1: path, no warning, no discovered fact); h2/h3 pin the
variable `auto_silent`/`auto` over the env (silent discovery vs warning).
