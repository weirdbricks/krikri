# krikri - Ansible-Compatible Automation Tool

**A compiled automation tool that runs Ansible playbooks - written in Crystal**

[![Version](https://img.shields.io/badge/version-1.0.0-blue)](https://github.com/weirdbricks/krikri)
[![Compatibility](https://img.shields.io/badge/ansible--core-2.21.6-brightgreen)](#-what-is-krikri)
[![Language](https://img.shields.io/badge/language-Crystal-black)](https://crystal-lang.org)
[![Homebrew](https://img.shields.io/badge/homebrew-tap-blue)](#install-via-homebrew-macoslinux-prebuilt-binaries)

---

## Table of Contents

<table>
<tr>
<td valign="top">

- [What is krikri?](#-what-is-krikri)
- [How krikri differs from Ansible](#-how-krikri-differs-from-ansible)
- [AWS SSM Session Manager Support](#-aws-ssm-session-manager-support)
- [Performance](#-performance)
- [Quick Start](#-quick-start)
  - [Install via Homebrew](#install-via-homebrew-macoslinux-prebuilt-binaries)
  - [Build from source](#build-from-source)
  - [Example playbook](#example-playbook)
- [Command Reference](#-command-reference)
  - [Callback plugins](#callback-plugins)
- [Testing](#-testing)
- [Contributing](#-contributing)
- [License](#-license)
- [Why "krikri"?](#-why-krikri)
- [Acknowledgments](#-acknowledgments)

</td>
<td valign="top" align="right">

<img src="docs/krikri-mascot.png" alt="Kri Kri, the Cretan wild goat astronaut sipping iced coffee" width="260">

</td>
</tr>
</table>

---

## 📋 What is krikri?

krikri runs **standard Ansible playbook YAML directly**, unmodified - no
Python, no `ansible-core`, and no `pip` on either the controller or the target.
Compatibility data is baked into the compiled binaries, so it behaves
identically whether Ansible is installed or not. A role's own `library/*.py`
Python modules still run through the target's `python3`, and a collection's
Python plugins are executed from the environment when present; collection
modules krikri ships natively are listed below.

| By the numbers | |
|---|---|
| Compatibility target | ansible-core 2.21.6 (byte-for-byte console output) |
| Real Galaxy roles tested | 11,900+ |
| Open gaps | [GitHub issues](https://github.com/weirdbricks/krikri/issues) |
| Deliberate scope cuts | [KNOWN_MISSING.md](KNOWN_MISSING.md) |
| Third-party collection modules natively ported | 114 |
| Automated tests | 18,000+ |
| Cold run vs. `ansible-playbook` | 2.36x faster |
| Warm run vs. `ansible-playbook` | 7.17x faster |
| Fastest of the three benchmarked engines | 57 of 61 roles (93%) |

---

## 🔀 How krikri differs from Ansible

What changes when you swap `ansible-playbook` for `krikri-playbook`:

| Area | Difference |
|---|---|
| Module execution | Modules run as native compiled binaries - one fat multi-call plugin binary hardlinked under each module name, pre-uploaded once per host and cached (md5-deduplicated) - with no per-task Python interpreter startup or module templating. The biggest source of the speedup (see **Performance**). |
| Target architecture | Module binaries match the controller's CPU architecture. For a different-arch target (an x86_64 controller managing a Raspberry Pi, say), supply a `plugins-<arch>/` directory next to `krikri-playbook` - see [docs/build-from-source.md](docs/build-from-source.md#cross-architecture-targets). Without one, the run fails immediately with instructions. |
| SSH round trips | Consecutive tasks for the same host are batched into one round trip (`--no-batching` to disable). |
| Third-party collection modules | A `community.*` module runs natively once ported to a plugin (list: `AVAILABLE_PLUGINS` in `src/krikri/module_registry.cr`); otherwise, when the collection is available to the play, its Python plugin and `ansible.module_utils` imports execute from the environment like Ansible's. A module that is neither ported nor present fails with a load-time `couldn't resolve module/action` refusal. A role's own `library/*.py` modules work as usual. |
| Extra modules | `json_file` - a krikri-only JSON file editor; see [docs/json-file.md](docs/json-file.md). `github_release_install` - a krikri-only GitHub release binary installer (one idempotent task instead of the get_url + file + unarchive + symlink dance); see [docs/github-release-install.md](docs/github-release-install.md). |
| External modules | Any executable in any language via `--plugin-path DIR` or `KRIKRI_PLUGIN_PATH` - see [docs/external-plugins.md](docs/external-plugins.md). |
| Cloud provider modules | Out of scope, except AWS/EC2 (`ec2_instance` and its supporting modules, `aws_ec2` inventory). |

---

## 🔌 AWS SSM Session Manager Support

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

### Performance - Synthetic Tests

Measured with krikri 0.9.4274.

| Engine | Cold total (s) | Cold median (s) | Warm total (s) | Warm median (s) |
|---|---:|---:|---:|---:|
| ansible | 699.480 | 74.670 | 647.732 | 69.841 |
| mitogen | 421.576 | 46.591 | 383.538 | 42.814 |
| krikri (release) | 345.148 | 36.008 | 244.972 | 27.112 |

---

## 🚀 Quick Start

### Install via Homebrew (macOS/Linux, prebuilt binaries)

```bash
brew tap weirdbricks/krikri https://github.com/weirdbricks/krikri
brew install weirdbricks/krikri/krikri-multiarch
```

Covers macOS (arm64/x86_64) and Linux (arm64/x86_64), including both Linux
plugin sets so a Mac controller can manage Linux hosts (~79 MB) - no Crystal
toolchain needed. See [Build from source](docs/build-from-source.md#build-from-source) instead.

### Build from source

Build krikri-playbook from source and run its test suite - see
[docs/build-from-source.md](docs/build-from-source.md).

### Example playbook

Playbook syntax is standard Ansible's - see the
[Ansible documentation](https://docs.ansible.com/ansible/latest/playbook_guide/playbooks_intro.html)
for a full example and reference.

---

## 🎯 Command Reference

krikri mirrors Ansible's command-line tools:

| Ansible | krikri |
|---|---|
| `ansible-playbook` | `krikri-playbook` |
| [`ansible`](https://docs.ansible.com/ansible/latest/command_guide/intro_adhoc.html) | `krikri` |
| `ansible-lint` | [`krikri-lint`](docs/linting.md) |
| `ansible-vault` | `krikri-vault` |

`krikri-playbook vault` still works as an alias for `krikri-vault`.

Options and syntax follow Ansible's - see the
[Ansible command-line documentation](https://docs.ansible.com/ansible/latest/command_guide/index.html)
and `krikri-playbook --help`.

### Callback plugins

`profile_tasks` and `oneline` callback behavior, the `--krikri-oneline` flag,
and other output options are covered in
[docs/callback-plugins.md](docs/callback-plugins.md).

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
and other AI models: DeepSeek V4.1 Flash, GLM 5.3 Flash, MiMo V2.6 Pro,
and Meta's Ember 1.1.

**Ansible** and the Ansible logo are trademarks of Red Hat, Inc., registered
in the United States and other countries. This project is not affiliated
with, sponsored by, or endorsed by Red Hat, Inc. or the Ansible project.
