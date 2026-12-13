# #2519 - kpg composer chaos: krikri ran composer instead of failing the argspec

- Issue: https://github.com/weirdbricks/krikri/issues/2519
- Playbook: `000034-multi-composer-chaos` (krikri-playbook-generator,
  seed 1796935282), check mode
- Class: `Module failed` wording - the task failed on a later step

**What diverged.** The task mixes three injected faults: `no_dev: xfudnw`
(a wrong-typed bool), `executable`/`composer_executable` pointing at paths
that do not exist, and an invented option `executable_bogus`. Real
ansible fails at `AnsibleModule` setup:

```
argument 'no_dev' is of type str and we were unable to convert to bool:
The value 'xfudnw' is not a valid boolean. ...
```

krikri skipped the whole argspec pass and reached the module body, so it
reported the php path's execve failure instead:

```
Error executing command: [Errno 2] No such file or directory: b'.../out2.txt'
```

**Why.** `ArgumentSpecValidator.validate` runs `_validate_argument_types`
before `_validate_argument_values` and the module's additional checks
(`required_if` included), and `AnsibleModule` only ever surfaces
`errors[0]` - which is also why the invented option never shows (its
unsupported-parameters error is appended last). composer had no entry in
`data/argspecs.json` (the table was never regenerated after the native
port landed, the same gap #2508 fixed for docker_compose_v2_pull), so the
shared data-driven validator had nothing to check and the plugin's own
`required_if`/binary-lookup path answered. Both registered spellings -
`community.general.composer` and the `ansible.builtin.composer` redirect -
now carry the extracted spec, and `plugins/composer.cr` also opts into the
shared `BasePlugin#validate_bool_params!` pass so the module-setup side
keeps the same gate.

**Case.** The issue's `Composer #34.0` task verbatim, with the generator's
`/tmp/kpg-work` fixture paths moved under `playbook_dir` (the corpus may
only read inside its own scratch tree) and its `delegate_to: target2`
dropped so it runs on the local host; `flags.txt` carries `--check` as the
round ran. Argument validation happens before the module looks for any
binary, so the case needs no php or composer install.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6 + community.general 12.5.0 (the collection release the
kpg round resolved; the case pins it on `ANSIBLE_COLLECTIONS_PATH` at its
own `envcoll` tree, which ships that release's `composer.py`).
