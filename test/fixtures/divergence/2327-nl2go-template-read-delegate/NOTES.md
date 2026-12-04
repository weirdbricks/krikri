# #2327 - nl2go.hetzner_firewall: delegate_to: lost through include_tasks:

- Issue: https://github.com/weirdbricks/krikri/issues/2327
- Role: `nl2go.hetzner_firewall` (round round29940020, cold and warm)
- Class: `get-list-of-origin-firewall-templates|cold|changed`

**What diverged.** The role's `tasks/main.yml` imports `templates/main.yml`
with `delegate_to: localhost` (plus `run_once:`), and that file reaches
`read.yml` through its own `include_tasks:`. In ansible-core the import's
`delegate_to:` becomes the parent Block of both files, and `delegate_to` is a
parent-inherited attribute, so the tasks `read.yml` loads run on the
controller. krikri inherited the keyword only as far as the import's own
parse-time flattening: the `include_tasks:` statement inside
`templates/main.yml` carried `delegate_to: localhost`, but the tasks it loaded
dynamically did not. The first task therefore ran on `testhost` instead of the
controller, which in the round meant becoming `root` on the target (where the
host is already root, so no escalation happened) rather than sudo on the
controller (where the round's sudo was broken) - krikri got an API
`401 Unauthorized` while real ansible printed its
`Premature end of stream waiting for become success` sudo failure, and the
fatal line lost the `-> localhost` label.

**Fixture.** The role's own three-file chain, with `tasks/main.yml` verbatim,
`templates/main.yml` verbatim and `templates/read.yml`'s failing task kept
as-is except for its uri parameters: the round's url (the public Hetzner Robot
API) and its credentials cannot run in a corpus case, so `url` points at a
closed loopback port and the role's `defaults/main.yml` credentials are the
role's own shipped placeholders. Both engines fail that request identically,
so what the case pins is the connection the failure is attributed to - real
ansible prints `fatal: [testhost -> localhost]`, which krikri only reproduces
once the dynamically loaded task inherits the delegate. `become:` is dropped
from the play: the round's play-level `become: true` is not part of this
mechanism, and a case cannot depend on the runner's own sudo policy.
