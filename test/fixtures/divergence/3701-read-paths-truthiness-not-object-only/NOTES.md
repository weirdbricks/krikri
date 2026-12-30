# #3701 - expression read paths: truthiness positions are object-only reads

- Issue: https://github.com/weirdbricks/krikri/issues/3701
- Task: template lookup whose conditional tests a lazy container (`{{ (a | upper) if d else 'x' }}`)
- Class: tier 1 behaviour (an unread member's lookup runs because the truthiness
  read was treated as a whole-container read)

**What diverged.** The condition's test (`d`) only asks whether the lazy container
is true, which real Jinja answers from its length without rendering any member.
Krikri recorded truthiness positions (`cond.test`, `not`'s operand, the left
operand of `and`/`or`) through whole-value collection, so `d`'s unread member `b`
rendered too and its `lookup('pipe', ...)` created `hit1`. Real ansible renders
`AA literal` and leaves `hit1` absent.
