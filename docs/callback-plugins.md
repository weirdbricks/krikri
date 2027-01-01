# Callback plugins

Two callback shapes are emulated, byte-matched against ansible-core
2.21.6; anything else is a hard startup error rather than a silent
divergence:

- `ANSIBLE_CALLBACKS_ENABLED=ansible.posix.profile_tasks` (or the legacy
  short form `profile_tasks`, comma-separated list like Ansible's) prints
  a wall-clock timestamp line under every TASK/RUNNING HANDLER banner and
  a TASKS RECAP block after PLAY RECAP ranking tasks by duration.
  `--krikri-profile-tasks` enables the same display directly, without the
  collection check. The env-var spelling needs ansible.posix installed, like
  real: without it the callback cannot load and real's `Skipping callback
  plugin ..., unable to load` warning is what prints instead.
- `ANSIBLE_STDOUT_CALLBACK=oneline` (or `ansible.builtin.oneline` /
  `ansible.legacy.oneline`) replaces
  the whole default output surface with one line per host result
  (`localhost | CHANGED | rc=0 | (stdout) hi` for command-family results,
  `localhost | SUCCESS => {compact json}` for the rest), no banners and no
  PLAY RECAP - plus the deprecated callback's own `[DEPRECATION WARNING]`
  (2.21.6 shape: `Origin: <Config env: ANSIBLE_STDOUT_CALLBACK>` and the
  configured spelling repeated under it). `default` is accepted as a
  no-op; every other stdout callback value (`minimal`, `dense`, ...)
  errors.

The `-o` / `--one-line` / `--krikri-oneline` flag turns the oneline
display on without the env var. **This is a krikri extension, not
parity**: real `ansible-playbook` rejects `-o` (it is adhoc-only there,
verified against 2.21.6), so accepting it cannot break an upstream
playbook command line. The krikri-only convenience switches are grouped
under "Krikri-specific options:" in `--help`: `--krikri-profile-tasks`,
`--krikri-oneline`, and its unprefixed alias `-o` / `--one-line`.

Everything else - `--syntax-check`, `--list-hosts`, `-e`, `--start-at-task`,
vault subcommands and the rest - is documented in
`krikri-playbook --help`.
