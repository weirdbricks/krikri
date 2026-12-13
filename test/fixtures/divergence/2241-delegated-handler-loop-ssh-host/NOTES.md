Issue: https://github.com/weirdbricks/krikri/issues/2241

Role: alvistack.podman (rocky, round round29937306). Its handlers/main.yml
notifies `podman | systemctl restart podman.service`, which runs
`ansible.builtin.service` on every play host by looping `ansible_play_hosts`
with `delegate_to: "{{ item }}"`.

Divergence: on krikri the handler went UNREACHABLE with
`Failed to connect to the host via ssh: ssh: Could not resolve hostname
undefined` (`unreachable=1`, exit 4) where ansible restarted the service and
carried on (`ok=10`, exit 0).

Root cause: a templated `delegate_to:` is resolved at the END of the task's
variable build, and for a looped one the loop variable is not bound yet. The
lenient render answers that with this codebase's unresolved sentinel
`undefined`, and the delegate fill then treated it as a real host name,
stamping `ansible_ssh_host: undefined` (the origin rarely defines the legacy
spelling, so the fill is not skipped for it) into the task's own context.
`ConnectionSettings.resolve` prefers `ansible_ssh_host`, so the handler dialled
a host literally named "undefined". A regular looped task escapes it because
its own per-item re-resolution overwrites the value; a looped HANDLER never
re-resolves the delegate's vars, so the poisoned value survives to dispatch.
Local-connection runs hide the bug entirely - the hostname is never used.

The case pins the delegate's resolved `ansible_ssh_host` from a `debug:`
handler instead of the role's `service:` (restarting podman.service would
mutate the run machine); the delegate resolution is module-independent, and
this needs no transport at all. The notification comes from a
`delegate_to: localhost` task so no target host is contacted. Verified to
diverge on the unfixed tree: krikri printed
`delegate ssh host=undefined` there.
