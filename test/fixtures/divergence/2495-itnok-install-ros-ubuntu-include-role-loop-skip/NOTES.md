# #2495 - itnok.install_ros_ubuntu's looped include_role: loses the all-items-skipped line

- Issue: https://github.com/weirdbricks/krikri/issues/2495
- Role: `itnok.install_ros_ubuntu` (2.0.1), ubuntu, cold and warm phase, round
  `logs___1796838774`.
- Class: recap + display gap - one missing `skipping: [testhost]` line, and
  `skipped=13` where real recaps `skipped=12`.

**What diverged.** The role's `Install ROS '{{ install_ros_distro }}'` task is
an `include_role: itnok.manage_pkg_ubuntu` over two
`{ os_release: bionic|focal, snake: python|python3 }` items, gated on
`when: ansible_distribution_release == item.os_release`. Neither item matches a
modern Ubuntu release, so the whole looped task skips - and real ansible
reports that as the two per-item `skipping: [testhost] => (item={...})` lines
PLUS one bare `skipping: [testhost]` for the loop finisher, all of it counting
as a single `skipped` in the recap. krikri printed only the two item lines and
booked one skipped per item:

```
 TASK [Install ROS 'melodic'] ***************************************************
 skipping: [testhost] => (item={'os_release': 'bionic', 'snake': 'python'}) 
 skipping: [testhost] => (item={'os_release': 'focal', 'snake': 'python3'}) 
-skipping: [testhost]
...
-testhost                   : ok=38   changed=3    unreachable=0    failed=1    skipped=12   rescued=0    ignored=0   
+testhost                   : ok=38   changed=3    unreachable=0    failed=1    skipped=13   rescued=0    ignored=0   
```

The same round also caught the role's `itnok.is_ubuntu` URL check registering a
different `uri:` result for a 403 after a redirect (see below).

**The include_role: side.** Ansible recaps a looped task once no matter what
its items did: its loop finisher marks the aggregate result `skipped` (msg
`All items skipped`) only when EVERY item skipped, and only that aggregate
feeds the stats - a skipped item inside a partially-run loop contributes
nothing. `execute_include_tasks` already had exactly this deferral
(`run_include_tasks_once`'s `defer_when_stats:`), but `execute_include_role`
never got it: `run_include_role_once` incremented `skipped` per item and the
caller had no aggregate. `run_include_role_once` now takes the same
`defer_when_stats:` and the looped caller prints the bare trailing line (with
its `{"changed": false, "msg": "All items skipped"}` dump at -v) and books the
one `skipped`.

**The uri: side.** `itnok.is_ubuntu`'s `Create list of reachable URLs` task
loops over the registered `uri:` results, so its item labels print each whole
result dict - and krikri's differed: real reported
`url: http://us.archive.ubuntu.com/ubuntu` with `redirected: false`, krikri the
`/ubuntu/` redirect target with `redirected: true`. urllib raises HTTPError for
any response it cannot hand back as a success (here the 403 the mirror answers
after its 301 to `/ubuntu/`), and `fetch_url`'s error leg only updates
msg/body/status - never the `url` its info dict was seeded with. So a FAILING
uri task always reports the original request url and `redirected: false`, even
when it followed a redirect to reach the error. krikri now does the same, and a
failing result keeps uri.py's `uresp` key order (content, redirected, url,
status, response headers, msg, elapsed, changed) instead of the old
failure-only order.
