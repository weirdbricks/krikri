# #2901 - a flow-style `when:` list points its Origin at `[`

- Issue: https://github.com/weirdbricks/krikri/issues/2901
- Modules: `ansible.builtin.debug` (the failing `when:` list)
- Class: structured output (`Origin:` context)

**What diverged.** For a `when:` LIST, real ansible-core 2.21.6 labels the
conditional-failure chain's "caused by" Origin with the FAILING CLAUSE's own
token. krikri located the whole `when:` value node instead, so a flow-style
(inline) sequence pointed one column left, at the `[`:

    Origin: site.yml:5:13      krikri (the `[`)
    Origin: site.yml:5:14      real (the failing item's opening quote)

The block list form (`when:` followed by `- nope`) already matched, because
the folded-list scan walks its item lines; nothing walked a flow sequence's
items, which live inside one YAML node.

**Why.** `locate_conditional_origin` now reads a `[`-opening value's own text
(the whole sequence, continuation lines included since YAML folds them),
splits it at its top-level commas and matches each item's text the same way
the folded-list branch matches its item lines, pinning the Originating item's
start column. The same reading backs assert's `that:` chain, which picks the
failing item by index instead; an unreadable or unmatched sequence keeps the
old value-token position.

**Fixture.** The issue's own repro, adapted only to run against localhost;
`expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`.
