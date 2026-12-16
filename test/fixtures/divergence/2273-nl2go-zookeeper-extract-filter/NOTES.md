# 2273 - nl2go.zookeeper: a hostvars extract-filter read warned too late

- Issue: https://github.com/weirdbricks/krikri/issues/2273
- Role: `nl2go.zookeeper` (ubuntu), round round29938291, krikri 0.9.3420 at
  commit 68514b5186b1.

## What diverged

Two INJECT_FACTS_AS_VARS blocks, swapped. Real printed

```
defaults/main.yml:24:20   zookeeper_members: "{{ groups['all'] | map('extract', hostvars, 'ansible_default_ipv4') ... }}"
defaults/main.yml:25:22   zookeeper_member_id: "{{ ansible_default_ipv4.address }}"
```

and krikri printed the same two lines in the opposite order.

The member-id read is a plain top-level fact read, and krikri warns for it at
the `set_fact` task that templates it - exactly where real does, which is the
SECOND of the two tasks. The members read reaches `ansible_default_ipv4` only
through the `extract` filter, where the fact name is a filter ARGUMENT
(`map('extract', hostvars, 'ansible_default_ipv4')`) rather than a
`hostvars[...]` subscript, so krikri's hostvars read scan never saw it: no
block was printed while the loop source that first reads the default rendered
(the role's "Convert ZooKeeper members to dict" task). The block only appeared
later, when the role's `.j2` template rendered the value again, which put it
after the member-id block - so the two blocks came out swapped.

## Fix

`ConditionalEvaluator`'s hostvars read collector now also recognises
`map('extract', hostvars, <key>)` and `x | extract(hostvars, <key>)`, naming
the fact at the first `morekeys` key (the tagged one; a deeper path such as
`['ansible_default_ipv4', 'address']` still names only the first). The read
then reports at the templating operation that renders the value, like real.

## Case

The role's `defaults/main.yml` shipped verbatim (its line numbers are the
Origins), and the role's first two `tasks/config.yml` tasks verbatim - the loop
over `zookeeper_members` and the `zookeeper_member_index` write. Nothing
touches the host, so the case runs on any Linux box.

The loop prints the host's default IPv4 address, so `fakebin/ip` (reached
through `env.txt`'s PATH) pins it to 192.0.2.10 (issue #2952). The role and
playbook are unchanged: both INJECT_FACTS_AS_VARS reads still come from
gathered facts.
