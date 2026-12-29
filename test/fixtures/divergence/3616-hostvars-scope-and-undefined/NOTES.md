# #3616 - hostvars other-host scope and undefined members

- Issue: https://github.com/weirdbricks/krikri/issues/3616
- Task: hostvars[other] renders in the other host's own entry scope, and a
  hostvars member whose template bottoms out undefined is undefined (not raw
  template text).
- Class: tier 1 behaviour (wrong value / raw template text leak)

Hostvars entry rendering now uses only that host's own entry scope (no
reading-host play/role/task vars), and selected deferred members propagate
their undefined marker with message/origin to the engine.
