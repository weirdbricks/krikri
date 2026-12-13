# #2581 - apache2_module's post-change checks match community.general 12.5.0

- Issue: https://github.com/weirdbricks/krikri/issues/2581
- Class: output gap (post-change verification / get_bin_path / argspec truthiness)

**What diverged.** The plugin had been ported from community.general
13.5.1's apache2_module rewrite rather than the 12.5.0 release krikri's
baked collection pins target:

- 12.5.0's `_set_state` re-runs `_module_is_enabled` after
  `a2enmod`/`a2dismod` and, when the module is still not in the wanted
  state, fails with `Failed to set module ...` carrying the command's
  rc/stdout/stderr. `ignore_configcheck` only absorbs the FIRST failing
  `-M`; it is not an escape from that check. krikri reported changed=true
  with the warning twice instead.
- 12.5.0's `warn_mpm_absent: false` silences the AH00534 warning
  entirely; krikri fell through to a generic `Error executing ...`
  warning.
- 12.5.0 tests `if not identifier:` with Python truthiness, so a
  whitespace-only identifier is kept verbatim; krikri used
  `String#presence`, which drops it and guesses the name instead.
- 12.5.0 leaves `AnsibleModule._check_locale`'s result in `os.environ`
  for run_command children; 13.5.1 is the release that forces
  `LANGUAGE=C LC_ALL=C` per command. krikri carried that forced export.
- Real `get_bin_path` appends /sbin, /usr/sbin and /usr/local/sbin and
  skips empty `$PATH` fields; `command -v` does neither (an empty field
  is the cwd to a shell).

**Fix.** Removed the configcheck fallback (the second `-M` always
decides), made `warn_mpm_absent` a true silencer, deduplicated warnings
the way `module.warn` does, kept whitespace-only identifiers, enabled
the engine's `module_locale_fallback?`, and switched the a2mod/
apache2ctl lookups to `find_required_binary` - the engine's port of
`get_bin_path`.

**Fixture.** Fake a2enmod/a2dismod/apache2ctl on the task PATH. The
tasks pin: a normal enable + no-op, the whitespace-only identifier, a
broken config where a2enmod succeeds but the second `-M` still fails
(with and without `warn_mpm_absent`), an absent no-op under the same
broken config, and an empty first `$PATH` field with an a2enmod decoy in
the cwd.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6 plus community.general 12.5.0. The capture tool's
scratch `HOME` hides `~/.ansible/collections` and falls back to the
package-bundled 13.5.1 tree (whose apache2_module is the source of the
wrong fallback), so the capture ran with `ANSIBLE_SITE_PACKAGES` pointed
at a directory symlinking the 2.21.6 `ansible/` package next to the
pinned 12.5.0 `ansible_collections/` tree (the 2170-kpg-zypper case's
convention).
