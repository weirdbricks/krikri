# #3120 - community.general.redis: no python3-redis import gate on the target

- Issue: https://github.com/weirdbricks/krikri/issues/3120
- Found by the kpg byte-comparison sweep's zero-history pass over
  `community.general.redis` (kpg microVM golden, `--check` rows).
- Class: behavioural - a task real fails before any connection, krikri runs.

**What diverged.** The kpg golden's targets only got `python3-redis` from the
playbook's own `apt: name=python3-redis` provisioning task, so under `--check`
(where that install cannot happen) real's module stopped at community.general's
module_utils import gate (`fail_imports` in `plugins/module_utils/redis.py`
12.5.0: `missing_required_lib('redis')` plus the captured import traceback
under the result's `traceback` key) while krikri - whose RESP client needs no
Python library - proceeded to the connection attempt and reported
`Module failed: unable to connect to database: Error 111 connecting to
localhost:6379. Connection refused.`

**Root cause.** `plugins/redis.cr` speaks the redis wire protocol natively and
never reproduced the module_utils import gate, so a host real cannot run the
module on at all, krikri ran against.

**Fix.** `plugins/redis.cr` reproduces `fail_imports(module,
module.params["tls"])` at the point real runs it - after `AnsibleModule()` (so
after argument validation, which a bad `command:` choice still fails first
at), before `redis_auth_params`, the command dispatch and any connection. The
message is Ansible's own `missing_required_lib` wording
(`Krikri.missing_required_lib_message`), and the `traceback` key is the
counterfeited payload render of the import failure
(`Krikri.payload_import_traceback`): one frame at the module_utils file inside
the ansiballz payload zip (`<tmp>/ansible_community.general.redis_payload_<rnd>/
ansible_community.general.redis_payload.zip/ansible_collections/community/
general/plugins/module_utils/redis.py`, line 18 `from redis import Redis`),
ending on Python's own error line, which the gate's import probe reports
verbatim. The certifi half fires only when the task sets `tls: true`
(`needs_certifi`), joins its message and traceback after redis's, and both
tracebacks come from the one payload directory a single module run draws -
all live-verified against ansible-core 2.21.6 + community.general 12.5.0 in a
bare venv with neither package.

**Where the gate sits (live-verified vs 2.21.6 + 12.5.0):**

- `command: bogus` -> `value of command must be one of: config, flush, replica,
  slave, got: bogus` (AnsibleModule validates before fail_imports)
- no `command:` -> the missing-library failure (the gate precedes "A valid
  command must be provided")
- `command: config` without `value:` -> the missing-library failure (the gate
  precedes the module's own value crash)
- with the library importable -> the task runs exactly as before (pinned by
  test/unit/redis_plugin_test.cr against the fixture RESP server, and the
  live arm in 3120-redis-live-server/task.yml)

**Fixture.** `playbook.yml` carries the kpg golden's failing task shape
(`command: config`, `name: maxclients`, `value: 1000`, default login_host)
under `--check`, the mode the golden's rows diverged in. `inventory.ini` pins
`ansible_python_interpreter=/usr/bin/python3` so the message's interpreter
path is machine-independent (the machine name in it normalizes to `<HOST>`,
issue #2029's rule). `env.txt` points `ANSIBLE_COLLECTIONS_PATH` at the
case's `envcoll/` tree, the community.general 12.5.0 release's own
`plugins/modules/redis.py` and `plugins/module_utils/redis.py` (the pinned
collection release - a later community.general renamed the module_utils file
to `_redis.py`, which moves the traceback's frame). The case depends on the
pinned interpreter having NO `redis` package (like 2219's missing
python3-firewall case); the same arm is forced host-independently by
test/integration/redis_lib_gate_test.cr's stub packages.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6 (exit 2, recorded in `exit_code.txt`). The traceback's
payload directory is the one part that cannot be pinned: real draws it from
`tempfile.mkdtemp` per module run, so two real runs of the same task disagree
on it - `Krikri::DivergenceTranscript` collapses both engines' draw to
`<PAYLOAD>`, and kpg's `ByteDiff::MASKS` needs the same entry
(`krikri-playbook-generator` is read-only for this fix; its `ansible-tmp-*`
entry does not cover the `ansible_<module>_payload_<rnd>` shape). Everything
else - the zip basename, the frame's inner path, `line 18`, the source line,
the error line, the message, the result keys and the exit code - compares
byte for byte.
