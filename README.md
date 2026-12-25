# krikri - Ansible-Compatible Automation Tool

**A single-binary automation tool that runs Ansible playbooks - written in Crystal**

[![Version](https://img.shields.io/badge/version-0.9.4217-blue)](https://github.com/weirdbricks/krikri)
[![Compatibility](https://img.shields.io/badge/ansible--core-2.21.6-brightgreen)](#-what-is-krikri)
[![Language](https://img.shields.io/badge/language-Crystal-black)](https://crystal-lang.org)
[![Homebrew](https://img.shields.io/badge/homebrew-tap-blue)](#install-via-homebrew-macoslinux-prebuilt-binaries)

---

## 📋 What is krikri?

krikri parses and runs **standard Ansible playbook YAML directly** -
the same syntax you already write, unmodified. There's no Python, no
`ansible-core`, no `pip`, and no collections install required, on either
the controller or the target - it's one compiled binary
(`krikri-playbook`) plus a directory of small compiled module binaries.
It never needs, reads or depends on an Ansible installation: module-name
resolution, collection-releases gating and the deprecation text it
counterfeits all come from krikri's own baked tables (captured at build
time from the pinned ansible-core release and a pinned collection set),
so the same playbook behaves identically on a controller with ansible-core
and collections installed and on one that has never seen them. A role's or
playbook's own `library/*.py` Python modules still run, through the
target's `python3`, imports and all; no collection module is ever run in
place of a native plugin.

Three binaries ship: `krikri-playbook` (runs playbooks, the
`ansible-playbook` equivalent), `krikri` (ad-hoc commands, the `ansible`
equivalent) and `krikri-lint` (the `ansible-lint` equivalent).

| By the numbers | |
|---|---|
| Compatibility target | ansible-core 2.21.6 (byte-for-byte console output) |
| Real Galaxy roles tested on real hosts | 9,000+ ([status per role](ROLES_TESTED.md)) |
| Open gaps | [GitHub issues](https://github.com/weirdbricks/krikri/issues) |
| Deliberate scope cuts | [KNOWN_MISSING.md](KNOWN_MISSING.md) |
| Third-party collection modules natively ported | 99 |
| Automated tests | 15,500+ passing |
| Cold run vs. `ansible-playbook` | 2.36x faster |
| Warm run vs. `ansible-playbook` | 7.17x faster |
| Fastest of the three benchmarked engines | 57 of 61 roles (93%) |

---

## 🔀 How krikri differs from Ansible

What changes when you swap `ansible-playbook` for `krikri-playbook`:

| Area | Difference |
|---|---|
| Module execution | Each module is a small native binary, uploaded once and cached - no per-task Python interpreter startup or module templating. The biggest source of the speedup (see **Performance**). |
| Target architecture | Module binaries are compiled for the controller's CPU architecture (real Ansible ships Python modules, so it has no such constraint). A different-arch target (an x86_64 controller managing a Raspberry Pi, say) gets binaries from a `plugins-<arch>/` directory next to the `krikri-playbook` executable when one was built there - run `./build.sh` on a machine of that architecture and copy the resulting `bin/plugins/` directory across as `plugins-<arch>/`. Without one, the run fails immediately with those instructions, before uploading anything the target could not execute. External plugins (below) use the same key in their own `plugins-<key>/` subdirectories. |
| SSH round trips | Consecutive tasks for the same host are batched into one round trip (`--no-batching` to disable). |
| Third-party collection modules | Not vendored wholesale: a `community.*` module runs only once ported to a native plugin (list: `AVAILABLE_PLUGINS` in `src/krikri/module_registry.cr`); anything else fails with a load-time `couldn't resolve module/action` refusal. A role's own `library/*.py` modules work as usual. |
| Extra modules | `json_file` - a JSON file editor with no Ansible counterpart (ansible-core and community.general ship only the in-memory `json_query`/`json_patch` filters), so a playbook using it does not run under `ansible-playbook`. Both `json_file:` and `krikri.json_file:` spellings resolve. It sets or removes one key of a JSON document in place (dotted `key:`, any JSON `value:`, a `changes:` list for several keys, `state:`, `create:`, `backup:`, `indent:`, owner/group/mode and SELinux arguments, check mode and `--diff`), modeled on `ini_file`'s shape. |
| Modules outside the krikri tree | Any module can be supplied as an external executable in any language through `--plugin-path DIR` (repeatable) or `KRIKRI_PLUGIN_PATH` - no fork and no krikri rebuild per plugin or per release. The executable speaks the same stdin-JSON/stdout-JSON protocol as a built-in module (`protocol: 1`); per-platform builds live in `plugins-<key>/` directories inside the plugin root. See [docs/external-plugins.md](docs/external-plugins.md). |
| Cloud provider modules | Out of scope, except AWS/EC2 (`ec2_instance` and its supporting modules, `aws_ec2` inventory). |

---

## 🔌 AWS SSM Session Manager

Run plays over a Systems Manager session instead of ssh - no AWS CLI, no
`session-manager-plugin`, no S3 bucket needed on the controller. Requirements,
supported options and limits are in [docs/aws-ssm.md](docs/aws-ssm.md).

---

## ⚡ Performance

Native compiled modules, one persistent SSH connection per host, and
batched round trips make the biggest difference on **idempotent
re-runs** - the common case for a config-management tool running on a
schedule, where most tasks find nothing to change.

A 3-way benchmark against `ansible-playbook` and `ansible-playbook`
with the Mitogen strategy plugin, across a 100-role random sample, found
61 roles where all three engines produced an identical successful
outcome:

| Phase | Ansible | Ansible + Mitogen | krikri-playbook | krikri vs Ansible | krikri vs Mitogen |
|---|---|---|---|---|---|
| Cold (total) | 2176.6s | 1246.2s | 920.6s | **2.36x faster** | **1.35x faster** |
| Cold (median/role) | 22.04s | 11.54s | 5.32s | 3.43x faster | 1.82x faster |
| Warm (total) | 1328.0s | 598.2s | 185.3s | **7.17x faster** | **3.23x faster** |
| Warm (median/role) | 14.49s | 6.97s | 2.00s | 7.99x faster | 4.00x faster |

krikri-playbook was the fastest of the three engines in 57 of 61 roles
(93%, see the table at the top). Full methodology and the broader
78-role set: see
[ansible-vs-mitogen-vs-krikri.md](ansible-vs-mitogen-vs-krikri.md).

Per-role cold/warm timings: see [ROLES_TESTED.md](ROLES_TESTED.md).

---

## 🚀 Quick Start

### Install via Homebrew (macOS/Linux, prebuilt binaries)

```bash
brew tap weirdbricks/krikri https://github.com/weirdbricks/krikri
brew install weirdbricks/krikri/krikri
```

Covers macOS (arm64/x86_64) and Linux (arm64/x86_64) - no Crystal
toolchain needed. See [Build from source](docs/build-from-source.md#build-from-source) instead.

That default macOS install carries only macOS plugin binaries; a Mac
controller managing **Linux** hosts fails on the first task with "no
linux-x86_64 plugin binaries available". For that use the opt-in
multi-arch formula, which additionally installs both Linux plugin sets
(~79 MB vs ~27 MB):

```bash
brew install weirdbricks/krikri/krikri-multiarch
```

### Build from source

Build krikri-playbook from source and run its test suite - see
[docs/build-from-source.md](docs/build-from-source.md).

### Example playbook

Playbook syntax is standard Ansible's - see the
[Ansible documentation](https://docs.ansible.com/ansible/latest/playbook_guide/playbooks_intro.html)
for a full example and reference.

---

## 🎯 Command Reference

```bash
krikri-playbook playbook.yml                          # basic run
krikri-playbook -i inventory.ini playbook.yml         # inventory
krikri-playbook --check playbook.yml                  # dry-run
krikri-playbook --diff playbook.yml                   # show file diffs
krikri-playbook -v playbook.yml                       # verbose
krikri-playbook -l webservers -t deploy playbook.yml  # host limit / tag filter
krikri-playbook --ask-vault-pass playbook.yml         # vault-encrypted playbooks/vars
krikri-playbook --no-batching playbook.yml            # one SSH round trip per task
krikri-playbook --forks 10 playbook.yml               # host concurrency (default: 5)
krikri-playbook --gathering smart playbook.yml        # fact gathering policy
krikri-playbook --plugin-path ./my-plugins playbook.yml  # external module plugins
```

`--forks` defaults to 5, like ansible-playbook. A fork here is a cheap
fiber, not a forked Python interpreter, so larger values (e.g. `--forks 25`)
are safe and faster on big inventories; `--forks 1` runs one host at a time. `--gathering` takes
`implicit` (the default, every play re-gathers), `explicit` (only plays
with `gather_facts: true`) or `smart`.

### Callback plugins

`profile_tasks` and `oneline` callback behavior, the `--krikri-oneline` flag,
and other output options are covered in
[docs/callback-plugins.md](docs/callback-plugins.md).

### Ad-hoc commands (`krikri`)

`krikri` is the ad-hoc counterpart of `krikri-playbook`, matching Ansible's
`ansible` command - use it just like `ansible`, with `krikri` in place of
`ansible`. See Ansible's
[Intro to ad-hoc commands](https://docs.ansible.com/ansible/latest/command_guide/intro_adhoc.html)
for syntax, patterns, modules and options.

---

## 🔍 Linting (`krikri-lint`)

A from-scratch `ansible-lint` reimplementation: same rules, output format and
exit codes. Usage, autofix options and the parity harness are in
[docs/linting.md](docs/linting.md).

---

## ✅ Testing

The full test suite and compatibility harness are covered in
[docs/build-from-source.md](docs/build-from-source.md#testing).

---

## 🤝 Contributing

Contributions welcome! Guidelines for contributing, building and testing are in
[docs/build-from-source.md](docs/build-from-source.md#contributing).

---

## 📄 License

GNU General Public License v3.0 or later (GPL-3.0-or-later) - see [LICENSE](LICENSE) and
[NOTICE](NOTICE) for details. krikri-playbook targets compatibility with Ansible, which is
also GPLv3+.

---

## 🐐 Why "krikri"?

The kri-kri (κρι-κρι) is the [Cretan wild
goat](https://en.wikipedia.org/wiki/Cretan_goat) - a sturdy, agile animal
native to Crete, found almost nowhere else.

---

## 🙏 Acknowledgments

We love Ansible, and this project wouldn't have been possible without it.

krikri-playbook exists because `ansible-core` is genuinely great software.
The playbook/role/inventory model, the module ecosystem, and the
Jinja2-based templating that this project spends so much effort matching
are Ansible's design - the product of more than a decade of real-world use
and the work of the Ansible community and Red Hat behind it. This project
is a tribute to that design as much as it is a reimplementation of it: we
admire it enough to have rebuilt its behavior, byte for byte where it
shows, in another language.

Where krikri-playbook is faster, that's simply a different execution model
(compiled binaries vs. a Python interpreter per task) - not a knock on
Ansible, which made the choices it made for good reasons of its own.
`ansible-core` is, and remains, the reference implementation this project
is measured against and tries to be worthy of.

This project was built with the help of AI coding assistants (Claude Code)
and other AI models: MiniMax, DeepSeek Flash, GLM 5.3 Express.

Thanks also to:

- [Crystal](https://crystal-lang.org/), the language this is built with
- [crinja](https://github.com/straight-shoota/crinja), which krikri used
  for Jinja2 templating before its own
  [krikri-jinja](https://github.com/weirdbricks/krikri-jinja) engine, and
  the other Crystal shards in `shard.yml`

**Ansible** and the Ansible logo are trademarks of Red Hat, Inc., registered
in the United States and other countries. This project is not affiliated
with, sponsored by, or endorsed by Red Hat, Inc. or the Ansible project.
