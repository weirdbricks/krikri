# #2773 - regex and YAML parse failures use PCRE/Crystal wording

- Issue: https://github.com/weirdbricks/krikri/issues/2773

**What diverged.** Three parser-level failures reported the underlying
library's wording instead of Python's:

- an invalid regex pattern (`'['`) leaked PCRE's `missing terminating ] for
  character class at 1` where Python's `re` says `unterminated character set
  at position 0`;
- a group reference the pattern lacks leaked krikri's own prefix
  (`regex_search: no such group: \g<1>`) where ansible reports `no such group`;
- an invalid YAML document leaked Crystal's inline mark
  (`mapping values are not allowed in this context at line 1, column 7`)
  where PyYAML's `MarkedYAMLError#__str__` puts each mark on its own
  `  in "<unicode string>", line L, column C` line, context first.

**Fixture.** One task per wording, each `ignore_errors: true` so all three are
recorded. The last task pins PyYAML's context-then-problem mark ordering.
`expected.out` is real ansible-core 2.21.6. Multi-document `from_yaml`
behaviour is issue #2734 and is not part of this case.
