# 3839 - is uri accepts invalid bracketed IPv6 netlocs real urlsplit rejects

- Issue: https://github.com/weirdbricks/krikri/issues/3839
- Source: audit sweep of src/krikri/krikri_jinja_filters.cr (uri_test_parse); no role
- Class: tier-1 behaviour (test verdicts)

Real ansible's uri/urn/url tests wrap urllib.parse.urlsplit, which
validates bracketed netlocs: a `]` without a matching `[` (and vice
versa) and a netloc whose `]` is followed by junk before the port
delimiter raise ValueError ("Invalid IPv6 URL"), which is_uri converts
to False; _check_bracketed_host additionally rejects a bracketed host
that is not an IPv6/IPvFuture literal. krikri's uri_test_parse
rejected only a `[` without a `]`, so 'http://]x/' and
'http://[::1]x/' answered true. The fix shares filter_core's urlsplit
bracket validation with the uri test.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.