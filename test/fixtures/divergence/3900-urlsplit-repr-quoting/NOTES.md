# #3900 - filter_core: urlsplit bracket-host and port errors use manual quoting instead of Python repr

Issue: https://github.com/weirdbricks/krikri/issues/3900

CPython surfaces the bracketed-host failure from `ipaddress` and the port cast
failure from urllib.parse with `!r` formatting, so a value containing a quote
or backslash is Python-repr quoted (double quotes when it holds `'` and no `"`,
backslashes doubled). krikri interpolated the raw text inside manual single
quotes, so `http://[it's]/` rendered `'it's'` instead of `"it's"` and a port
containing `'` rendered `'a'b'` instead of `"a'b"`.
