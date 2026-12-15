# #2872 - groupby does not double-quote a list attribute in its error

- Issue: https://github.com/weirdbricks/krikri/issues/2872

Jinja's `make_attrgetter` keeps a non-string attribute as ONE getitem
segment, so `groupby(['a','b'])` on dict items fails
`object of type 'dict' has no attribute ['a', 'b']` - the list repr is not
quoted again. krikri built the hint from the stringified attribute and its
missing-attribute wording added a second quote pair. The fix raises the
unquoted hint for a non-string attribute.

`expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`; krikri output is never used as the recording.
