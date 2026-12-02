# 2194 - pip with `requirements:` skipped ansible's freeze snapshot

- Issue: https://github.com/weirdbricks/krikri/issues/2194
- Role: grzegorznowak.query_exporter (ubuntu), round round29936378,
  `tasks/install.yml` "install runtime pip dependencies (if changed)"
- Evidence: `logs___1796178003/grzegorznowak_query_exporter/compare_cold.diff`

## What diverged

`ansible.builtin.pip` takes a `pip freeze` snapshot before AND after every
`requirements:`/VCS install (`if requirements or has_vcs:
_get_packages(...)` in `ansible/modules/pip.py`) and derives `changed` from
the two snapshots differing, not from pip's own "Successfully installed"
line. The role's venv pip could not import `distutils`, so real ansible's
probe failed with the fallback probe's argv - `cmd: [<venv>/bin/pip3,
"freeze"]` - and the install never ran. krikri's pip plugin took no
snapshot, ran `pip3 install -r requirements.txt` and reported that argv in
its failure (and its `changed` came from pip's output instead of the
snapshot difference).

krikri now probes the installed set first (the same
`pip list --format=freeze`-then-`pip freeze` fallback check mode already
used), fails with the fallback probe's argv when both fail, and compares
the after-install snapshot against the before one for its `changed`, like
pip.py.

## Case

The role's pip task, with the role's defaults inlined. The round's broken
venv cannot be committed, so the play builds one under `{{ playbook_dir }}`:
a `bin/activate` (so neither engine tries to create the venv) plus a
`bin/pip3` that fails every invocation with that pip's `distutils.cmd`
traceback. Both engines therefore reach the same real pip-module code paths
without touching a real virtualenv or the network.

The warm-phase divergence in the same round (a failed `systemd` restart
handler that real ansible fataled on and krikri reported changed) is the
role's service crash-looping into a different systemd state on the two
hosts, not a transcript difference the module can pin.

`expected.out` is `bin/krikri-capture-case`'s capture from ansible-core
2.21.6.
