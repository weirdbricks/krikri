# #2530 - apt_repository review (28.6% divergent share)

- Issue: https://github.com/weirdbricks/krikri/issues/2530
- Class: output text - argument-validation failures and their wording

**What diverged.** A differential review of krikri's apt_repository
against ansible-core 2.21.6 (live repros in mount namespaces over
scratch /etc/apt trees) found: the result `repo` field echoed the
normalized line instead of the param verbatim; an empty `repo`
failed with krikri's own "Invalid repository string: " instead of
real's "Please set argument 'repo' to a non-empty value"; a
`#`-prefixed repo line was accepted where real rejects it; the
missing-repo message lacked the plural; stored lines kept trailing
comments; disabled copies were duplicated instead of re-enabled;
already-present detection ignored whitespace variants; removes only
touched the first file and left raw bytes where real rewrites in
parsed form; `mode` was applied to pre-existing files; and a bare
`deb` repo invented a `.list` name where real crashes. The
validation-message half is pinned here; the file-mutation half
cannot run in-process (the module writes /etc/apt) and is covered
by the scratch-dir regression specs in
test/integration/apt_repository_test.cr.

**What the playbook pins.** Four failing tasks whose messages real
reports in order: missing repo, empty repo, invalid repo, and the
disabled (`#`-prefixed) repo line.
