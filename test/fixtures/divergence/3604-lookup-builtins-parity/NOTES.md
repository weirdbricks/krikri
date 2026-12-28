# #3604 - lookup builtins term, option and error parity

- Issue: https://github.com/weirdbricks/krikri/issues/3604
- Task: template, first_found, unvault, sequence, indexed_items, env, vars,
  config, varnames, nested/together, url, file, lookup/query no-args and
  lines lookups
- Class: tier 1 behaviour (wrong value, unrun plugin or swallowed error)

**What diverged.** The built-in lookups ignored options and later terms:
template lookup hardcoded delimiters/trim_blocks, dropped `#jinja2:`
headers and template metadata vars; first_found read only the first term
and coerced `skip: 'false'` as truthy; unvault swallowed missing files;
sequence/indexed_items ignored extra terms and kwargs; env split only on
spaces; varnames deduplicated and swallowed bad regexes; vars accepted
non-string terms and empty-name special cases; config returned a list
instead of comma-joining, ignored `on_missing`/`show_origin` and rejected
plugin-scoped options; nested/together returned values for zero terms;
url stripped lines instead of splitlines; file reported directories as
missing; no-arg lookup()/query() succeeded; the q() probe ran twice and
hand-rolled `lines` read only the first term. The engine and hand-rolled
lookup paths now agree with ansible-core 2.21.6.
