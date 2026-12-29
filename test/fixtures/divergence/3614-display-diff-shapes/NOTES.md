# #3614 - diff rendering normalizes each side independently

- Issue: https://github.com/weirdbricks/krikri/issues/3614

display_diff_entry only handled both-string or both-hash sides and
skipped null/mixed entries entirely. Real's _get_diff turns None into an
empty string, serializes any Mapping side independently, and renders the
unified diff whenever both before and after keys exist.
