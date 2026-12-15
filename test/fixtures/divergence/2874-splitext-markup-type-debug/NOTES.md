# #2874 - splitext returns a tuple, escape/safe/tojson a Markup

- Issue: https://github.com/weirdbricks/krikri/issues/2874

Found by the filter/test coverage audit (#2705). `os.path.splitext` returns a
Python tuple and Jinja's `escape`/`e`/`forceescape`/`safe`/`tojson` return
markupsafe's `Markup` (a str subclass). krikri registered `splitext` and
`type_debug` as JSON-level filters, so the pair came back a list and every
safe string a plain str - and a strict undefined reaching `type_debug` failed
outright where real answers `UndefinedMarker`.

The fix registers `splitext` natively (a `TupleValue`), `type_debug` natively
so it reads the boxed value, and wraps Jinja's `tojson` in `Markup` (Ansible's
own `to_json`/`to_nice_json` stay plain str, which this case does not cover).

`expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`; krikri output is never used as the recording.
