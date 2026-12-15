# #2876 - -u does not override a variable user

- Issue: https://github.com/weirdbricks/krikri/issues/2876
- Confirmed against ansible-core 2.21.6

## What diverged

In Ansible -u only supplies the DEFAULT of the remote_user keyword
(`context.cliargs_deferred_get('remote_user')` in playbook/base.py), so it
loses to every variable: an inventory `ansible_user=root` still dials root
under `-u cliuser`, a play-level `ansible_user` beats it, and only a host
with no user of its own falls back to cliuser. krikri wrote -u into
`host.vars["ansible_user"]` for every host, clobbering the inventory value.

## Case

Three ssh hosts (inventory user, no user, play-level user) point their
`ansible_ssh_executable` at the `fakessh` stub, which echoes the user it was
told to dial; `flags.txt` carries `-u cliuser`. `expected.out` is real
ansible-core 2.21.6's transcript, captured with
`bin/krikri-capture-case test/fixtures/divergence/2876-cli-user-vs-inventory-user`.
