# 3840 - is uri rejects NFKC-normalizable netlocs real urlsplit accepts

- Issue: https://github.com/weirdbricks/krikri/issues/3840
- Source: audit sweep of src/krikri/krikri_jinja_filters.cr (kind: engine); no role
- Class: tier-1 behaviour (test verdicts)

Real `urllib.parse.urlsplit` NFKC-normalizes the netloc (minus the ASCII
`@:#?` it legitimately carries) and raises `ValueError` only when the
normalized netloc contains a `/?#@:` delimiter, so a full-width letter such
as `ａ` (normalizing to `a` without introducing a delimiter) keeps
`'http://ａ.com/' is uri` true. krikri's `uri_test_parse` rejected any
netloc where any character changed under NFKC, so it answered false.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.