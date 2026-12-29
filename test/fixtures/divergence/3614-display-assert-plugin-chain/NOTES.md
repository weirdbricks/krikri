# #3614 - assert that: test/filter plugin failures split their cause chain

- Issue: https://github.com/weirdbricks/krikri/issues/3614

emit_assert_that_chain kept a plugin failure's underlying cause inline
on the wrapper record. Real prints the wrapper stanza (`The test/filter
plugin '...' failed.`) at the that: Origin and a third Origin-less
`<<< caused by >>>` record for the chained cause.
