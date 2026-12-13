# hifis.gitlab: Install GitLab Dependencies

- issue: https://github.com/weirdbricks/krikri/issues/2216
- role: hifis.gitlab (v1.6.1)
- round dir: `logs___1796203491/hifis_gitlab` (round 29936726, podman, krikri 0.9.3377 at commit ba27451d9)
- phase: cold, "block 23 TASK [hifis.gitlab : Install or upgrade GitLab.]"
- task pinned here: `tasks/install.yml`'s "Install GitLab Dependencies", the task whose
  apt-get command line diverged (the block the round reported is its downstream effect)

## What diverged

`package:` with `state: present` handed apt-get the WHOLE requested list, so this
dependency task (apt-transport-https, curl, gnupg, openssh-server, openssl, tzdata,
with gnupg missing) named the already-installed openssl on apt-get's command line.
`apt-get install` upgrades an installed package it is handed to the candidate
version, so krikri's host finished the task with openssl and libssl3t64 upgraded
where ansible's host still had both pending - and the role's own next apt-get call
("Install or upgrade GitLab.") then printed `11 not upgraded` against ansible's
`13`.

Ansible's apt.py `install()` appends only the specs that still need installing:

```python
if version_installable and ((not installed and not only_upgrade) or upgrade or not installed_version):
```

so with `upgrade=False` an installed, unpinned name never reaches the command.
krikri now builds its apt-get list the same way; the `state: latest` branch still
carries every name, matching apt.py's `upgrade=True`.

## The case

The playbook runs the role's task verbatim apart from `use: apt` (the role lets the
package action plugin pick the backend from `ansible_pkg_mgr`, which no local run
reproduces) and `become` (the corpus never runs as root), with the role's
`gitlab_dependencies` narrowed to `bash` plus `hello`: the divergence only exists on
a MIXED list, and which of the role's six dependencies are already installed varies
per host. `bash` stands in for the round's installed half, `hello` for the `gnupg`
its Ubuntu host was missing.

`--check` is required (a real install mutates the box), and in check mode apt.py
runs the same command with `--simulate`, whose output the module returns as its
`stdout` - so the recorded transcript reads the names back through
`register` + `debug`. `bin/apt-get` is the CLI stub (a case input, like #1724's
`rpm` stub) and `env.txt` leads PATH with it: real apt's simulate output carries
this box's own upgradable counts, which no second host could reproduce, while the
argument list is exactly what diverged. The stub drops the trailing `=version`
because apt.py pins every candidate its own python-apt cache resolved where krikri
hands the bare spec - an older spelling difference that no real run can observe,
and not what this case is about.

Before the fix krikri's transcript reads `bash\nhello` (both names handed to the
CLI); after it, `hello` alone - byte-identical to real ansible-core 2.21.6, whose
side `expected.out` was captured with `bin/krikri-capture-case`.

The host only has to have `bash` installed and `hello` somewhere in its apt cache;
dpkg-query/apt-cache themselves run for real, which is what makes that split.

## The issue's other half, and the retired live row

Issue #2216 also carries `markosamuli.linuxbrew`'s rocky/dnf divergence (round
29936805): a failing group install reported an empty `results` list where real
ansible keeps the entries it had already marked. That one genuinely needs a real
dnf host, so it was recorded as a `live/cases.txt` row - and that table is keyed by
ISSUE, not by case, so with the row in place every future gate for #2216 took the
live-only path and never looked at this branch's replayable case (its justification
probe even re-derived the round's torn-down `work/` tree and saw a task with no
module). The row is therefore retired: the in-process case is now the issue's
coverage, and the dnf half's krikri-owned decision stays pinned by
`test/unit/dnf_install_failure_shape_test.cr`'s issue 2216 cases.

## Why the task is the dependency one

The round's divergent block is "Install or upgrade GitLab.", whose own parameters
(`name: gitlab-ee=19.6.2-ee.0`, a single pinned name) never carry a mixed list and so
cannot express the bug: a single requested name is always handed to apt-get by both
engines. The state it left behind came from this earlier task in the same file.
