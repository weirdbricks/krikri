# #3684 - filter_core: urlsplit accepts invalid bracketed hosts without _check_bracketed_host validation

Issue: https://github.com/weirdbricks/krikri/issues/3684

CPython's urllib.parse calls `_check_bracketed_host` on a bracketed host,
rejecting anything that is not an IPv6 address or an IPvFuture literal (and
rejecting IPv4 addresses in brackets). krikri validated bracket placement and
pairing only, so `[abc]` was accepted with hostname `abc`; real ansible raises
`'abc' does not appear to be an IPv4 or IPv6 address`.
