# #2665 - get_url accepts checksum algorithms hashlib/digest_from_file rejects

- Issue: https://github.com/weirdbricks/krikri/issues/2665
- Class: `get_url` checksum verification; found by an A/B sweep against
  real ansible-core 2.21.6.

**What diverged.** get_url.py splits `checksum:` into
`algorithm, checksum` and hands the name to
`module.digest_from_file`, which looks it up VERBATIM in
`AVAILABLE_HASH_ALGORITHMS` (basic.py, built from
`hashlib.algorithms_available`): an unknown name, and any name not
spelled exactly as hashlib spells it (so `SHA1:`), fail_jsons with
`Could not hash file '<path>' with algorithm '<name>'. Available
algorithms: ...`. A `shake_*` name is in the dict, so it gets past
the lookup and dies as an uncaught TypeError at `.hexdigest()`.

krikri downcased the name in get_url's parse_checksum AND folded
every unrecognised name onto SHA1 in BasePlugin#native_checksum, so
`checksum: "sha257:<the file's sha1>"` VERIFIED, and
`checksum: "SHA1:<correct sha1>"` verified too.

**Fix.** parse_checksum no longer downcases (only the value is
lowercased, as in get_url.py); native_checksum does an exact-name
lookup over hashlib's fourteen guaranteed names (sha3_*/blake2*
included, mapped to their OpenSSL spellings) and raises
UnknownHashAlgorithmError with real's wording, which get_url renders
as the bare fail_json at both digest points (existing-dest skip and
staged-copy verification) and as the module-crash brief for shake_*.
stat/find's checksum_algorithm choices check moved into the shared
helper and find gained the check it never had (its bogus name folded
onto SHA1 too); copy/fetch only ever pass literals and are
unaffected.

## Corpus fit

Every get_url here runs over an existing dest, so real's
digest_from_file names the dest path - normalized to `<WORK>` - and
no random staged-tempfile path reaches the transcript. The
"Available algorithms:" tail is joined from a dict built over a
hashlib SET, so its order varies per module process (two real runs
already disagree); DivergenceTranscript now sorts it exactly like
the `Valid booleans include:` enumeration, membership still pinned.
