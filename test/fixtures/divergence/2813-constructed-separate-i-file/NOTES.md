# #2813 - constructed source given as its own `-i` file applied to an empty inventory

- Issue: https://github.com/weirdbricks/krikri/issues/2813
- Class: inventory parse (constructed source outside a directory, repeated `-i`)

**What diverged.** A `constructed` source given as its own `-i` file was
parsed into a fresh, empty inventory, so its compose/groups/keyed_groups
applied to no hosts and created nothing. Real's inventory manager hands
every plugin the ONE shared inventory, so the constructed source
transforms the hosts the earlier `-i` sources already merged.

**Fix.** `parse_sources` now recognises a `plugin: constructed` file and
applies its options to the merged inventory at its own position in the
`-i` order (through `apply_constructed_source`, like the directory path
from #2714). A constructed source listed before the hosts source still
transforms nothing, and two constructed sources apply in order (the
second sees the first's compose vars), both live-verified against
ansible-core 2.21.6.

**Fixture.** `inventory.ini` is the issue's `hosts.ini` (`[app]` with the
local-connection interpreter pin); `constr.yml` is the issue's constructed
source extended with a compose and a keyed_group so the transcript shows
all three option kinds. The constructed source reaches the run through
`flags.txt` (one CLI token per line), after the hosts source. The playbook
prints `group_names`, which is `["app", "made", "tier_web"]` on real
ansible-core 2.21.6 and was `["app"]` before the fix. `env.txt` pins
`PYTHONWARNINGS=ignore` for this box's capture-machine cryptography
warning (same as 2714).

The same behaviour was confirmed for `ansible-inventory --list` (group
`made` holds `app1`), for the reversed `-i` order (no `made`), and for
`ansible-playbook` (this transcript).
