# #2369 - githubixx.etcd: a no_log copy loses its [ERROR] block for every item

- Issue: https://github.com/weirdbricks/krikri/issues/2369
- Role: `githubixx.etcd` (rocky), round `logs___1796487818`
- Class: output gap (fatal error block)

**What diverged.** The role's `Copy certificates` task
(`ansible.builtin.copy`, `no_log: '{{ ansible_verbosity < 3 }}'`, a loop over
`etcd_certificates`, `src: "{{ etcd_ca_conf_directory }}/{{ item }}"`) has no
controller-side source tree in `$HOME`, so every item fails. Real prints the
`[ERROR]: Task failed:` / `Origin:` / `<<< caused by >>>` block for each item
above its censored `failed:` line; krikri printed only the censored lines, so
the operator lost the only explanation of why the copies failed.

**Why.** `Krikri::ResultDisplay`'s no_log path suppresses ansible's uncensored
`[ERROR]` block on purpose (the upstream display leaks a no_log task's data,
issue #271) and printed it only for messages ansible itself composes. copy's
controller-side src miss is raised by the copy ACTION plugin, before any module
result exists, so the censoring no_log applies to a result never reaches it -
real always prints the block, and the text names only the controller-side path
ansible searched (never a file's contents). The wrapper wording and its shape
test now live in one place, `Krikri::NeedleLookup` (`ACTION_FAIL_PREFIX`,
`action_fail_message`, `action_fail_not_found`), which the executor's result
emitter, the display's caused-by chain and the no_log gate all call.

**Fixture.** The role's task copied verbatim, adapted to localhost: `dest`
lands under the case's own `<WORK>`, and the role defaults it reads are inlined
as play vars (`etcd_certificates` is the role's own list). `HOME` is the case's
scratch tree, so `~` expands inside `<WORK>` and both the capture and every
replay agree. The trigger is the same exchange property as the round: a
templated src copy under no_log whose src misses on the controller.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.
