# Build from source & testing

## Build from source

Crystal is only needed to *build* from source (the
[Homebrew tap](../README.md#install-via-homebrew-prebuilt-binaries)
ships prebuilt binaries). The `ssh` CLI on `PATH` is needed for remote targets -
SSH goes through native `ssh`/`ControlMaster`, not a bundled library.

```bash
# Install dependencies
shards install

# Build (all plugins + the CLI)
./build.sh
```

The binaries are written to `./bin/` - add that directory to your `PATH` (or
prefix the commands below with `./bin/`).

## Testing

```bash
# Full minitest suite (test/ - unit, integration, lint; time-sharded onto
# 6 worker processes by measured test weight)
scripts/minitest.sh

# Same suite on 4 worker fibers per shard (default is 8)
scripts/minitest.sh -- -p 4

# Ansible compatibility harness - runs the same playbooks through
# ansible-playbook and krikri-playbook side by side and diffs the result
crystal run compat/run.cr
```

See [compat/README.md](../compat/README.md) for what the compatibility
harness covers and how it works.

For output parity specifically, `scripts/output_parity.sh OUTDIR
playbook.yml...` runs a playbook under `ansible-playbook` and
`krikri-playbook` and diffs stdout, stderr and the exit code byte for byte
(it needs a `ansible-playbook` installed). The separate
[krikri-playbook-generator](https://github.com/weirdbricks/krikri-playbook-generator)
repo goes wider: it generates valid and deliberately mutated playbooks per
module and compares both engines on them in fresh containers.

## Cross-architecture targets

Module binaries are compiled for the controller's platform. For a target on
a different platform (a different CPU architecture, or a different OS on the
same architecture), run `./build.sh` on a machine of the target's platform and
copy the resulting `bin/plugins/` directory next to `krikri-playbook` as
`plugins-<key>/`: `plugins-<arch>/` when the target runs the controller's own
OS (an x86_64 Linux controller managing an aarch64 Linux target:
`plugins-aarch64/`), or `plugins-<os>-<arch>/` when it runs a different OS (an
arm64 macOS controller managing an aarch64 Linux target:
`plugins-linux-aarch64/`). Without it, the run fails immediately with those
instructions, before uploading anything the target could not execute. External
plugins use the same key in their own `plugins-<key>/` subdirectories.

## Contributing

Contributions welcome! Please:

1. Review the existing code structure and [KNOWN_MISSING.md](../KNOWN_MISSING.md)
2. Verify any Ansible-compatibility claims against `ansible-playbook`
   output, not just documentation
3. Test your changes thoroughly (`scripts/minitest.sh`, and `compat/run.cr` for
   plugin behavior changes)
4. Submit a pull request with a clear description
