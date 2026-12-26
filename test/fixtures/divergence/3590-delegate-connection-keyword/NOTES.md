# #3590 - delegated task ignores its task/block/play connection: keyword

- Issue: https://github.com/weirdbricks/krikri/issues/3590
- Task: `delegate_to:` with a `connection: local` play/block/task keyword
- Class: tier 1 behaviour (task ran on the wrong connection)

**What diverged.** ansible-core 2.21.6 resolves a delegated task's connection
from the delegate's variable set (`get_vars(play, host=delegate, task)`) when
that defines `ansible_connection`, and otherwise from the task's inherited
`connection:` keyword (task > block > play, whose default is `-c`), falling
back to ssh. krikri's `connection_keyword` returned nil for any delegated
task and `delegated_dispatch_vars` forced the delegate's inventory
`ansible_connection` (or ssh), so a delegate with no `ansible_connection`
variable ignored `connection: local` and ssh'd instead. Origin inventory
vars never apply to the delegate; play/task/extra vars and the delegate's
own var do; implicit localhost's `ansible_connection=local` is a real host
var and still loses to a play/task var. `always-fail` stands in for the dead
ssh endpoint used by the unreachable cases.
