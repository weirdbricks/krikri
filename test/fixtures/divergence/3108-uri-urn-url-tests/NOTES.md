# 3108 - uri.py's uri/urn/url tests follow urlparse, not a regex

- Issue: https://github.com/weirdbricks/krikri/issues/3108
- Source: kpg batch 3108-a probe (p2_tests/p21_uri_tests), "builtin tests" axis
- Class: tier-1 behaviour (test verdicts)

ansible's uri.py tests wrap `urllib.parse.urlparse`, whose `_coerce_args`
turns None into b'' and only raises for an operand without `.decode` - so
`is uri` is True for every string a parse accepts (`''`, `'x'`,
`'[abc'`, `'a b'`, `'http://<x>'` all True) and for `none`, False only
for ints/floats/bools/containers; the only strings that fail the parse
are an unbracketed IPv6 netloc and a netloc carrying an NFKC-invalid
character. `is urn` filters the lowercased `urn` scheme ('URN:x:y' is a
urn); `is url` adds a non-empty netloc or a `file` scheme ('//host/x' is
a URL, 'mailto:a@b' is not, and a bogus port never fails the parse).
krikri matched these with a `scheme://\S+` regex and answered False for
shapes real answers True (and True for none). Both evaluator layers (the
krikri-jinja registration and the hand-rolled ConditionalEvaluator) now
share `KrikriJinjaFilters.uri_test` (issue #3108, live-verified vs
2.21.6).
