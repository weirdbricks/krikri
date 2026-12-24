# #3410 - interpreter discovery ignored the ansible_interpreter_python_fallback var (and the baked list was stale)

- Issue: https://github.com/weirdbricks/krikri/issues/3410 (root-cause audit: #3315)
- Task: the play's implicit `Gathering Facts` with
  `ansible_interpreter_python_fallback: ['/krikri/no/python3.14', '/krikri/no/python3']`.

**What diverged.** Real resolves INTERPRETER_PYTHON_FALLBACK through
config with the task vars as its variable layer
(interpreter_discovery.py), so the `ansible_interpreter_python_fallback`
var replaces the baked list for both the probe and the warning's
`(tried [...])` enumeration. Krikri's discovery always probed its baked
list and ignored the var. The baked list itself also still carried
ansible-core 2.19.11's entries (no python3.14, python3.8 still present)
after the parity target moved to 2.21.6, so both copies
(facts_gatherer.cr and python_lib_gate.cr's Krikri::INTERPRETER_FALLBACK)
were aligned to 2.21.6 and deduped into one shared constant.

**Fixture.** A play whose only surface is interpreter discovery: the var
names two absent interpreters, so real warns `No python interpreters
found for host 'localhost' (tried ['/krikri/no/python3.14',
'/krikri/no/python3']).` and gathers under the /usr/bin/python3
fallback. `env.txt` silences an unrelated host cryptography import
warning from the recording. `expected.out` was captured from real
ansible-core 2.21.6 via `bin/krikri-capture-case`.
