# 3842 - is uri with a mapping `schemes` argument tests key membership

- Issue: https://github.com/weirdbricks/krikri/issues/3842
- Source: audit sweep of src/krikri/krikri_jinja_filters.cr (kind: engine); no role
- Class: tier-1 behaviour (test verdicts)

Real ansible's `is_uri` evaluates `x.scheme in schemes`, so a mapping
`schemes` argument tests membership of the parsed (lowercased) scheme
among the mapping's keys, values ignored ('http://x' is uri({'http': 1})
is true, {'https': 1} false, 'HTTP://x' is uri({'http': 1}) true because
urlparse lowercases the scheme). krikri's `uri_test` handled only String
and Array `schemes` values and answered false for a Hash.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.