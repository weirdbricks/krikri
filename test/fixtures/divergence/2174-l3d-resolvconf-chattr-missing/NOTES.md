# l3d.resolvconf: "Resolv.conf is ino longer immutable." fails on a host without chattr

- issue: #2174
- role: l3d.resolvconf
- round: round29935941 (krikri 0.9.3344, commit 51024dfc1cb8)
- phase: cold and warm (block 5), plus the PLAY RECAP that follows it
- task: Resolv.conf is ino longer immutable.
- divergence: `ansible.builtin.file` with `attr: '-i'` on a host that has no
  `chattr` binary (a minimal container image - no e2fsprogs):

  ```
  ansible: ok: [testhost]
  krikri:  fatal: [testhost]: FAILED! => {"changed": false, "msg": "chattr failed - Error while setting attributes: ... 'chattr': No such file or directory"}
  ```

  and the ignored task left krikri's recap one `ignored` higher than ansible's
  (`ignored=1` vs `ignored=0`).

Ansible resolves chattr with `get_bin_path('chattr')` inside
`set_attributes_if_different` and, when the lookup comes back empty, does
nothing at all and leaves the task's changed flag alone; krikri executed the
bare name and raised when the exec failed. Fixed by resolving the binary the
same way and skipping the attribute change when it is absent.

## Corpus fit

`expected.out` is a fresh capture of `playbook.yml` from real ansible-core
2.21.6 over this directory. `<WORK>` stands in for the case's scratch
directory.

Adaptations that keep the transcript about THIS divergence:

- `gather_facts: false`: the task needs no facts (the round's role does not
  gather them either).
- the role's `become: true` is dropped: a localhost capture cannot sudo, and
  nothing is written - the missing chattr is what the divergence is about.
- `path` names the `resolv.conf` that ships with this case instead of
  `/etc/resolv.conf`, so the replay never touches the real resolver config
  (the replay box's `/etc/resolv.conf` is usually a systemd-resolved symlink,
  where krikri infers `state=link` - a different divergence).
- the task's `environment: PATH: /nonexistent/2174-no-chattr-bin` reproduces
  the round's host: chattr is on no directory the module searches. The
  module's PATH is what `get_bin_path` reads, so this is the same lookup
  failure a host without e2fsprogs has.
- the role's `register`/`changed_when` are kept, so the recap's `ignored`
  counter is part of the comparison; `resolveconf__immutable` (the role
  default the expression reads) is spelled out as a play var.

The task body was lifted verbatim from
`roles/l3d.resolvconf/tasks/main.yml:6`; `inventory.ini` pins the interpreter
on the `[local]` host, the only spelling both engines read alike.

Capture it with:

    bin/krikri-capture-case test/fixtures/divergence/2174-l3d-resolvconf-chattr-missing
