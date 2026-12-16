# #2754 - `with_random_choice` spliced a templated list element into the terms

- Issue: https://github.com/weirdbricks/krikri/issues/2754
- Class: behaviour (the wrong loop items)

**What diverged.** `with_random_choice: ["{{ pair }}"]` is one term, the
list, so the loop item is the list. krikri spliced it into the term set and
picked one element. The same splice collapsed `with_cartesian` over two
templated lists into one flat row, and a template nested inside a list
element was left unrendered.

**Why.** `resolve_loop_lookup` could not tell a scalar `with_x: "{{ l }}"`
(real uses the list as the terms) from a sequence element (real keeps it as
one term): the parser handed both over as a one-element array.

**Fixture.** Every random choice has a single possible answer.
`collections/` carries community.general's cartesian lookup, as in #2757.
`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.
