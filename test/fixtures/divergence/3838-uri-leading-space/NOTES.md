# 3838 - uri/url/urn tests reject leading-space strings real urlsplit strips

- Issue: https://github.com/weirdbricks/krikri/issues/3838
- Source: audit sweep of src/krikri/krikri_jinja_filters.cr (kind: engine); no role
- Class: tier-1 behaviour (test verdicts)

Real `urllib.parse.urlsplit` lstrips WHATWG C0-control-or-space characters
(0x00-0x20) before parsing, so a leading space does not change the
scheme/netloc verdict: `' http://x' is url` and `' urn:x' is urn` are both
true. krikri's `uri_test_parse` stripped only tab/CR/LF throughout, so
leading-space inputs failed the scheme/netloc checks and answered false.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.