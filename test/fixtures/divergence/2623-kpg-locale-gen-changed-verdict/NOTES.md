# #2623 - locale_gen: `changed` is the post-apply state, not a prediction

- Issue: https://github.com/weirdbricks/krikri/issues/2623
- Playbook: kpg locale_gen shapes, re-established live on current `main`
  against ansible-core 2.21.6 + community.general 12.5.0
- Class: behaviour - the changed-vs-ok verdict (and the recap's changed count);
  structured output - the ubuntu_legacy `deprecations` result field

**Why this is live-only.** Both shapes need locale_gen's glibc apply, which
rewrites `/etc/locale.gen` and runs `locale-gen` as root: a corpus case may
never do that, and an unprivileged replay cannot produce the transcript either.
The decision logic krikri owns is pinned in-process by
`test/unit/locale_gen_command_test.cr` (`LocaleGenCommand.apply_required?` and
`.changed?`).

**What diverged.** krikri predicted the verdict from the pre-apply presence
check (`present` changes when a locale is missing, `absent` when all are
present). Real's `StateModuleHelper` instead tracks a `state_tracking`
variable: `__init_module__` sets it from the system, `__quit_module__`
re-derives it from a FRESH `locale -a` after the apply, and `changed` is that
variable's own change-tracking - so it is the before/after comparison. When the
apply runs but cannot reach the requested aggregated state, real reports
**ok** and krikri reported **changed**:

```
- community.general.locale_gen: {name: fr_FR.UTF-8, state: present}
  # fr_FR.UTF-8 is in SUPPORTED but /etc/locale.gen holds only
  # "# fr_FR ISO-8859-1": nothing to uncomment, so locale-gen still
  # generates nothing and fr_FR.UTF-8 is still absent afterwards.
  real:   ok: [localhost]       {"changed": false, ...}
  krikri: changed: [localhost]  {"changed": true, ...}

- community.general.locale_gen: {name: C.UTF-8, state: absent}
  # C.UTF-8 is compiled (in `locale -a`) with no locale.gen line to comment
  # out, so it is still there afterwards.
  real:   ok: [localhost]       {"changed": false, ...}
  krikri: changed: [localhost]  {"changed": true, ...}
```

An apply the system reached still reports changed in both directions, which the
two controls in `task.yml` cover. Check mode is unaffected: real skips the
apply and re-reads an untouched system, so it always reports unchanged - which
krikri already did.

**Prerequisite.** `/etc/locale.gen` must hold no line for the requested name,
so the replay's first task curates it (the Debian stock file lists every
SUPPORTED entry and would let the apply succeed). The host needs the `locales`
package.

## Also here: the ubuntu_legacy mechanism's deprecations

Reachable only when `/etc/locale.gen` is absent and
`/var/lib/locales/supported.d` exists, real's `__init_module__` calls
`module.deprecate(...)`, so EVERY result - `exit_json` and `fail_json` alike -
carries a `deprecations` entry between `failed` and `name`:

```
{"changed": false, "failed": false, "deprecations": [{"msg": "On this machine
mechanism=ubuntu_legacy is used. This mechanism is deprecated and will be
removed from in community.general 13.0.0. If you see this message on a modern
Debian or Ubuntu version, please create an issue in the community.general
repository", "collection_name": "community.general", "version": "13.0.0",
"deprecator": {"resolved_name": "community.general", "type": null}}],
"name": ["de_DE.UTF-8"], "ubuntu_mode": true, "mechanism": "ubuntu_legacy"}
```

and the callback prints the block (part of the cosmetic warning tier, but the
registered field is tier-2 structured output a `when:` can read):

```
[WARNING]: Deprecation warnings can be disabled by setting `deprecation_warnings=False` in ansible.cfg.
[DEPRECATION WARNING]: On this machine mechanism=ubuntu_legacy is used. ... This feature will be removed from collection 'community.general' version 13.0.0.
```

krikri emitted neither. Both are now built from the plugin's own mechanism
field (`_ansible_core_deprecations` carries the printed text, the same
two-key convention `ModuleUtilsDeprecations` uses); the tasks at the end of
`task.yml` swap the mechanism over, exercise a success, an absent and an
availability failure, and swap it back. Live-verified: stdout, stderr and end
state identical, the block printed once for all three tasks like real's
deduped Display.

