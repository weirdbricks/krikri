# #3616 - hostvars[other] carries the include_vars layer

- Issue: https://github.com/weirdbricks/krikri/issues/3616
- Task: a hostvars entry is that host's get_vars() view, so it includes
  include_vars values between facts and registered/set_fact - for inventory
  hosts and the implicit localhost alike.

**What diverged.** build_hostvars skipped @included_vars entirely. It now
merges @included_vars[host] after facts and before registered/set_fact.
NOTE: hostvars['localhost'] lazy lookup is provided by the cross-owner
hostvars lookup change (implicit localhost is no longer materialized in the
live hash).
