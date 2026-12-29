# #3616 - vars magic dict lazy members and snapshot keys

- Issue: https://github.com/weirdbricks/krikri/issues/3616
- Task: `vars` dict keys are cheap (no eager member rendering), undefined
  values remain keys, subscripted reads prepare only the reached member, and
  TQM/PlayContext-only magic vars stay out of the snapshot view.
- Class: tier 1 behaviour (unread member lookup fails / membership wrong)

Structure-only reads and unread keys keep raw stored values; accessed paths
are prepared narrowly; undefined values stay in the dict.
