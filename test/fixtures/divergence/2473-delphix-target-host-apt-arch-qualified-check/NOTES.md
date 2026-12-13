# delphix.target-host: Install required packages

- issue: https://github.com/weirdbricks/krikri/issues/2473
- role: delphix.target-host (galaxy)
- round dir: `logs___1796798781/delphix_target-host` (round 29946736, podman, krikri 0.9.3567 at commit bff3c14e8bef)
- phase: check, "block 9 TASK [delphix.target-host : Install required packages]"
- task pinned here: `tasks/setup-Debian.yml`'s "Install required packages", the task
  whose status line diverged (`ansible=[ok]`, `krikri=[changed]`)

## What diverged

The role's `apt: name={{ packages }} state=present update_cache=true` task reported
`changed` in `--check` where real ansible reported `ok`, and the PLAY RECAP
followed (`changed=1` against `changed=0`).

The task is idempotent on the round's host by then - the cold run installed all
four of the role's `__packages` (`libc6:i386`, `libstdc++6:i386`, `nfs-common`,
`sudo`), and both engines' warm runs agreed on `ok`. Ansible's apt.py asks
python-apt, whose installed-ness lookup resolves the requested name exactly as
the task spelled it, so an arch-qualified `libc6:i386` is a satisfied name: it
never reaches the `apt-get install` command line, and the module exits
`changed=False`.

krikri's own dpkg pre-check ran `dpkg-query -W -f='... ${Package} ...'` and keyed
its status hash on the bare name (`libc6`), which is what `${Package}` prints.
The requested `libc6:i386` then had no entry of its own, the package was counted
as missing, and the resulting `apt-get install --simulate` run made the task
`changed` - apt.py reports `changed=True` for every install that reaches the
command line, which is precisely what check mode did here.

The fix asks dpkg for `${binary:Package}` - the arch-qualified spelling, the same
identity python-apt keys on - and keeps both spellings in the status hash, so a
plain provider lookup still resolves while an arch-qualified request matches its
own entry.

## The case

The role's task verbatim, with the `__packages` list narrowed to the entry that
diverged: the arch-qualified `libc6:i386`. The other three names are
plain-named and were already idempotent.

The qualifier is spelled from the host's own architecture instead of the role's
literal `i386`: a corpus case runs against whatever dpkg the gate host carries,
and what the issue is about is the arch-qualified SPELLING of an installed
multi-arch package, not i386 in particular. `libc6` is the one package every
Debian host has installed under its own arch, and it is `Multi-Arch: same`, so
dpkg genuinely reports it as `libc6:<arch>`. The `dpkg_architecture` var maps the
uname-shaped architecture fact (`x86_64`, `aarch64`) to dpkg's (`amd64`, `arm64`);
an unknown arch fails the case loudly rather than recording a wrong transcript.

`--check` is required (a real install mutates the host). Before the fix krikri's
transcript reads `changed: [localhost]` plus `changed=1` in the recap; after it,
byte-identical to real ansible-core 2.21.6, whose side `expected.out` was
captured with `bin/krikri-capture-case`.

Nothing in the case touches the host's package database: check mode only
simulates, and dpkg-query/apt-cache run for real (that is what makes the name
installed).
