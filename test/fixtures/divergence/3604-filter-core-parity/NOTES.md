# #3604 - FilterCore path, string, math, regex and collection parity

- Issue: https://github.com/weirdbricks/krikri/issues/3604
- Task: basename, normpath, splitext, path_join, commonpath, regex_escape,
  regex_replace, log/pow, b64encode/decode, split, urlsplit, set/zip/
  product/combination filters, rekey_on_member, combine, pep440 and hash
- Class: tier 1 behaviour (wrong value, crash, or swallowed filter error)

**What diverged.** The shared JSON-level filter core used Crystal/JSON
shortcuts instead of Python semantics: POSIX path helpers kept trailing
slashes/double-leading slashes and accepted empty components; regex_escape
used Crystal's escape set and ignored posix_basic; regex_replace accepted
invalid replacement templates and group refs; log/pow coerced strings and
returned NaN on domain errors; b64decode crashed display on non-UTF-8
bytes and ignored urlsafe/encoding; split ignored Unicode whitespace;
urlsplit accepted malformed IPv6 netlocs; set/zip/product filters treated
non-iterables as empty; combinations/permutations accepted negative r;
rekey_on_member swallowed invalid input; combine append_rp/prepend_rp
deduplicated; pep440 stripped dots. All now follow ansible-core 2.21.6; error cause-chain split shapes for rekey_on_member/version are tracked in issue #3606.
