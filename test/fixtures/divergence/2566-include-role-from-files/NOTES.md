# #2566 - include_role's defaults_from / handlers_from and the looped load order

- Issue: https://github.com/weirdbricks/krikri/issues/2566
- Scope: kpg's include_role review. Role include/import handling is shared
  (`RoleLoader.load_single_role`), so the same fix covers `import_role:`.

**What diverged.** Four separate shapes in the include_role path, all found
with a local repro against ansible-core 2.21.6:

1. `defaults_from:` was parsed and validated but never applied. Real's
   `Role._load_role_yaml('defaults', main=from_files['defaults'])` reads
   `defaults/<name>` INSTEAD of `defaults/main.yml`; krikri always read
   main.yml, so the role ran with the wrong defaults (here
   `default=from-main-defaults` where real says `from-alt-defaults`, and
   `main_only=absent` in real because main.yml is not loaded at all).
2. `handlers_from:` was likewise ignored, so a handler defined only in
   `handlers/<name>` was "not found in either the main handlers list nor in
   the listening handlers list" (a fatal) where real ran it.
3. A `*_from:` name that resolves to no file was silently treated as "no
   file, no data": real fails the include statement with
   `[ERROR]: Could not find specified file in role: handlers/nope` (no
   Origin block - the loader has no source position for it) plus the fatal
   line, halting the play for the host whatever `ignore_errors:` says.
   `Could not find specified file in role, its 'defaults/' is not usable.`
   is real's other wording, for a role with no such subdirectory at all.
4. A LOOPED include_role: loads and announces EVERY item's role before the
   first role's first task runs (real's strategy compiles the loop's whole
   included-file batch first). krikri ran item one's tasks before even
   printing item two's `included:` line - and, when one item failed to
   load, ran the other item's tasks where real runs none.

The transcript also pins that `vars_from:`/`tasks_from:`/`defaults_from:`/
`handlers_from:` are templates (real templates the whole from_files dict),
which the fix renders before the role is compiled.

**Why the ordering matters beyond display.** A failed item's load failure
marks the host failed while compiling the batch, so real then appends NO
blocks from the loop - not even the items that loaded fine.
