# #2150 - Gathering Facts ignored a role's own connection vars

- Issue: https://github.com/weirdbricks/krikri/issues/2150
- Role: `tecnativa.hetzner_rescue_installimage` (ubuntu), round round29935322
- Class: behavioural - `TASK [Gathering Facts]` ansible=[fatal] krikri=[ok]

**What diverged.** Real ansible failed the implicit Gathering Facts task on
the round's hosts (`UNREACHABLE! ... ssh: connect to host <HOST_IP> port 22:
Connection refused`) and halted the play at `ok=0 unreachable=1 failed=0`;
krikri gathered fine, ran the role's `configure installation` and `install
image` tasks and ended `ok=2 changed=1 failed=1` (exit 2 vs ansible's 4).

**Why.** The role's `vars/main.yml` carries `ansible_port: 22` (and
`ansible_python_interpreter: python3`). Ansible merges a play's static roles -
their `defaults/main.yml` AND their `vars/main.yml` - plus the play's own vars
and `vars_files` into every task's vars before the play's first task runs, the
implicit setup task included, so role vars outrank inventory host vars: the
round's inventory pinned `ansible_port=2322`, ansible dialed 22 instead and
went UNREACHABLE, while krikri's gather resolved the connection from the
host's inventory vars plus role *defaults* only and dialed 2322. The gather's
leading line was `ansible_python_interpreter` here too: with role vars in
scope, real ansible's setup module ran under the role's interpreter while
krikri discovered one (`Host 'testhost' is using the discovered Python
interpreter at '/usr/bin/python3.12'` in the round's krikri output).
`TaskExecutor#gather_facts_for_host_measured` now builds the implicit setup
task's var context from the same ladder a regular task uses
(`gather_connection_var_layers`: role defaults < inventory host vars < play
vars < vars_files < role vars < -e extra vars).

**Fixture.** The round's `site.yml` (minus `become:`, which a localhost replay
does not need) over the role's real `vars/main.yml` - `ansible_port: 22` kept
verbatim, `ansible_python_interpreter` pinned to a path that cannot exist so
the precedence is visible: `inventory.ini` pins
`/usr/bin/python3`, which loses to the role's value, so real ansible's setup
module fails with "The module interpreter ... was not found". A local
connection ignores `ansible_port`, which is why the round's own 2322-vs-22
symptom (needing two real hosts, one forwarding ssh on 2322) cannot be
replayed in-process. The role's own first task is kept as a `debug`, since the
gather fails before it runs.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.
