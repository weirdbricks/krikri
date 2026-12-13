# 2193 - galaxyproject.slurm: fact deprecation Origin'd at the wrong leaf

- Issue: https://github.com/weirdbricks/krikri/issues/2193
- Role: `galaxyproject.slurm` (ubuntu), round `round29936380`
- Evidence: `logs___1796178003/galaxyproject_slurm/compare_cold.diff`

## What diverged

The role's `defaults/main.yml` derives its distro switches from gathered
facts and embeds them in config leaves:

```yaml
__slurm_llnl: >-
  {{
    (ansible_distribution == 'Ubuntu' and ansible_distribution_major_version is version('22', '<')) or
    (ansible_distribution == 'Debian' and ansible_distribution_major_version is version('11', '<'))
  }}
__slurm_debian: "{{ ansible_os_family == 'Debian' }}"
...
  SlurmctldLogFile: "{{ __slurm_log_dir ~ '/slurmctld.log' if __slurm_debian else omit }}"
  SlurmctldPidFile: "{{ __slurm_run_dir ~ '/slurmctld.pid' if __slurm_debian else omit }}"
```

Rendering `slurm.conf.j2` reads `__slurm_config_merged`, whose leaves are
finalized in declaration order. Every one of those leaves is a conditional
expression, so real ansible reads the leaf's TEST (`__slurm_debian`, a fact
read at `defaults/main.yml:42:17`) before either arm, and the operation's
one deprecation block names that first access.

krikri's template probe estimated the operation's first read instead, and it
attributed the block to the arm: the earlier leaves' chains cancelled out
(several candidates disagreed), so the first leaf that resolved to a single
candidate was `SlurmctldPidFile`, whose appearance-order scan names
`__slurm_run_dir` first. The round printed one extra INJECT_FACTS_AS_VARS
block, Origin'd at `defaults/main.yml:30:18`, in all three phases - the 469
extra bytes of the PLAY RECAP diff.

## Case

`playbook.yml` runs the role's own `defaults/main.yml` and
`templates/slurm.conf.j2` through its `Install slurm.conf` task, with the
task's `dest` moved into the case's own tree and `owner`/`group`/`notify`
dropped (the role's other tasks install slurm packages and start services,
which a case host has neither of). `expected.out` is
`bin/krikri-capture-case`'s capture from ansible-core 2.21.6: one block, at
`defaults/main.yml:42:17` - the conditional's test, not its arm.
