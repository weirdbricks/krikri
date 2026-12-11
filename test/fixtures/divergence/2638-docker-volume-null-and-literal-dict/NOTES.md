# #2638 - docker_volume: a null `labels:` is absent, and a Python dict
# literal is a dict

- Issue: https://github.com/weirdbricks/krikri/issues/2638
- Module: `community.docker.docker_volume` (community.docker 5.2.1)
- Class: output gap (wrong failure / task run where real fails)

**What diverged.** Two dict-option shapes that get PAST Ansible's argspec:

1. `labels:` with no value. `parameters.py`'s `_validate_argument_types`
   skips a None outright when the option is not required and its spec
   default is None (`if value is None and not spec.get('required') and
   spec.get('default') is None: continue`), so real reads the option as
   absent. krikri demotes the null to `""` and failed the task with
   `dictionary requested, could not parse JSON or key=value`.
2. `labels: "{'a': 'b'}"`. `validation.py`'s `check_type_dict` tries
   `json.loads` and then Python's `literal_eval` on a brace-leading
   string, so real accepts the single-quoted dict. krikri only tried
   JSON and failed with `unable to evaluate string as dictionary`.

**Why.** The plugin's dict checks had neither `parameters.py`'s None skip
nor `check_type_dict`'s literal_eval fallback. Both now live in
`plugins/docker_volume.cr`'s `check_dict_type`/`parse_dict_values`
(`NULL_DEFAULTED_PARAMS`, `Krikri::PythonLiteral.dict_json`), so the
parsed dict the daemon receives is the same one real builds.

**Fixture.** Both tasks pin `docker_host: unix:///nonexistent/...` - the
first thing after the argspec that can fail - so the transcript proves
the option was ACCEPTED without needing a live daemon (the connect error
is the same on both engines).

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6 + community.docker 5.2.1.
