# #2605 - authorized_key exclusive must drop comments, invalid lines and repeated blobs

- Issue: https://github.com/weirdbricks/krikri/issues/2605
- Playbook: kpg `authorized_key` chaos case (`000035-multi-authorized_key-chaos` family)
- Class: file-bytes divergence (authorized_keys content after an exclusive write)

**What diverged.** `ansible.posix.authorized_key`'s `parsekeys()` builds a
dict keyed by each parsed key's blob, plus one entry per comment/invalid line
keyed by its raw bytes. `exclusive: true` deletes every dict entry that is not
a requested blob, so comments, unparseable lines and a repeated blob all
disappear, and `serialize()` then re-emits only the requested key. krikri's
helper kept a plain line array: comments and invalid lines survived exclusive,
and both copies of a repeated blob were written back.

**Fixture.** A localhost play seeds an `authorized_keys` file with a leading
comment, an unrelated RSA key, the requested ed25519 key twice (different
comments) and an invalid line, then runs `exclusive: true` against it with
`--diff` so the file rewrite and its diff are both pinned. `path:` points at
`{{ playbook_dir }}/authorized_keys` so every path normalizes to `<WORK>`;
`manage_dir: "false"` keeps the change to that one file.

`expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`, from this directory.

`user:` templates the running user's name so the module chowns the file to
that same account (root in a root-owned test run); the username never appears
in the transcript. `env.txt` suppresses deprecation warnings because the
2.1.0 collection on the developer's default ANSIBLE_COLLECTIONS_PATH imports
the deprecated `to_native`, while the pinned 2.2.2 capture tree does not.
