# Issue #3153: service `use: auto` fact routing

https://github.com/weirdbricks/krikri/issues/3153

Audit of `ansible.builtin.service` against ansible-core 2.21.6. The
service action plugin reads `ansible_facts.service_mgr`; a play var
named `ansible_facts` shadows the gathered facts dict in real Ansible
(even when facts are gathered), so `service:` dispatches to
ansible.legacy.sysvinit while an explicit `use: systemd` still wins.
The transcript pins both, plus the shadowing `ansible_facts` value.
