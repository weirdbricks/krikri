# #2323 - rhel9_stig still diverged after #2312: the device `links` order, and a package removal that swept its dependencies

- Issue: https://github.com/weirdbricks/krikri/issues/2323
- Role: `ansible-lockdown.rhel9_stig` (rocky host, round `logs___1796395140`
  in `krikri-role-tester`, krikri 0.9.3458)
- Class: output differs (same bytes, different order) + a task result
  (real `changed`, krikri `ok`)

**What diverged.** The round's cold transcript parted on three blocks. Two of
them are #2312's (the `\g<name>` backreferences in the role's `/etc/passwd`
parser, and this device `links` key order); this issue carries the third,
which #2312's own NOTES.md already called out as a separate host-state
divergence: `tasks/Cat2/RHEL-09-215xxx.yml`'s

```
- name: "MEDIUM | RHEL-09-215045 | PATCH | RHEL 9 must not have the gssproxy package installed."
  ansible.builtin.package:
    name: gssproxy
    state: absent
```

`changed: [testhost]` on the ansible side, `ok: [testhost]` on krikri's - and,
because the play aborted at `RHEL-09-411035` on krikri's side, the whole rest of
the role never ran (317 blocks against real's 537).

**Why the split.** Not the `gssproxy` task itself: the task before it,
`RHEL-09-215025`'s `package: name=nfs-utils state=absent`, is what left the two
hosts in different states. `gssproxy` is a dependency of `nfs-utils`, and
Rocky 9's dnf config defaults `clean_requirements_on_remove` to True, so a bare
`dnf remove nfs-utils` erases gssproxy and 20 further dependency packages along
with it (22 erasures in all on a freshly provisioned Rocky 9). krikri's
`package:` dnf backend ran exactly that bare command, so by the time the
`gssproxy` task ran the package was already gone and the task had nothing to do
(`ok`). Ansible's `dnf` module sets `conf.clean_requirements_on_remove =
self.autoremove` - False for a plain `state: absent` - so it erases only
`nfs-utils` and the next task still finds gssproxy installed (`changed`).

**Reproduced.** A `podman` container of the round's own engine image with
`nfs-utils` installed, running the two task bodies verbatim with
`connection: local`: real ansible-playbook reports `changed`/`changed`, the
unfixed krikri `changed`/`ok` (and `rpm -q gssproxy` shows the package gone),
the fixed krikri `changed`/`changed` again.

**Fixture.** The `gssproxy`/`nfs-utils` half cannot be a corpus case: it needs a
real dnf package removal mutating a real Rocky host, and on this box real
ansible cannot even import the `dnf` bindings, so no `expected.out` can be
captured from it at all. What the case keeps is the part of the round's own
task that IS replayable in-process - `PRELIM | Discover removable devices`, the
first block that diverged - narrowed the way #2312's case narrows it: its item
line is the recording host's own disks, so the play prints the key order of
every device's and partition's `links` subdict (`dict2items | map(attribute=
'key') | unique`, first-seen order, the same on any host since every device
carries all four keys). The host-state half is pinned in-process by
`test/unit/package_dnf_absent_clean_requirements_test.cr`, which asserts the
removal command carries `--setopt=clean_requirements_on_remove=False` and drops
it when `autoremove:` asks for the clean-up.

**Fix.** `plugins/package.cr`'s rpm absent branch now passes that `--setopt`
the way `src/krikri/plugin_helpers/rpm_package.cr#handle_remove` (the
`dnf:`/`yum:` modules) already did. This also stops every `package:
state=absent` in the roles krikri runs from erasing the dependencies that were
installed with the named package.
