# #2335 - rhel9_stig: an `included:` line kept the `Cat2/..` ascent, and a `file:` loop item put secontext last

- Issue: https://github.com/weirdbricks/krikri/issues/2335
- Role: `ansible-lockdown.rhel9_stig` (rocky host), split off #2323
- Class: output differs (same bytes, different text/order)

**What diverged.** Two blocks, both cold and warm:

1. `tasks/Cat2/RHEL-09-411xxx.yml`'s

   ```
   - name: "MEDIUM | RHEL-09-411095 | PATCH | RHEL 9 must not have unauthorized accounts. | Re-parse passwd file"
     when: discovered_accounts_removed is changed  # noqa no-handler
     ansible.builtin.include_tasks:
       file: ../parse_etc_passwd.yml
   ```

   printed `included: <role>/tasks/parse_etc_passwd.yml` on real and
   `included: <role>/tasks/Cat2/../parse_etc_passwd.yml` on krikri.

2. The homedir `file:` task's item line (the loop's items are the
   registered `file:` results, so the whole result dict prints): real ends
   the stat block `... 'state': 'directory', 'secontext': ..., 'size': 74`,
   krikri `... 'state': 'directory', 'size': 74, 'secontext': ...`.

**Why real collapses the `..`.** Ansible's include search
(`DataLoader.path_dwim_relative`) tries its raw first candidate
`os.path.join(role_path, "tasks", source)` and returns it only when
`os.path.exists` agrees - here that is `<role>/tasks/../parse_etc_passwd.yml`,
which does not exist. Every later candidate goes through `unfrackpath`
(`os.path.abspath`), which is what collapses the ascent, and one of those
(`<loader_basedir>/parse_etc_passwd.yml` with the loader basedir at
`tasks/Cat2`) is the real file. krikri's raw-form shortcut joined the ascent
onto the INCLUDING FILE's directory (`tasks/Cat2/../...`), a path real never
even considers, and printed it. Its raw form is anchored at the top of the
role's tasks/ tree instead; the literal `./` and `//` that real does print
raw (`<role>/tasks/./sub.yml`, `<role>/tasks/setup/common//configure.yml`)
keep working, as does a `..` whose raw candidate really exists
(`tasks/main.yml`'s `../sibling.yml` for a sibling at the role root).

**Why secontext precedes size.** `basic.py`'s `add_path_info` sets
`secontext` and then `size`, and a Python dict keeps insertion order, which
is what real prints wherever a raw dict is rendered (a loop item line,
`{{ r | to_json }}` - the `-v` dump sorts, so it hides this).

**Fixture.** The `included:` half replays exactly, so it is the case: the
role's `tasks/main.yml` -> `Cat2/RHEL-09-411xxx.yml` import chain trimmed to
the file holding the statement, that statement verbatim minus its
`when: ... is changed` gate (a real `user: state=absent` removal, host
state), and a `parse_etc_passwd.yml` cut down to a `debug:` because the
role's own parses `/etc/passwd` (its per-line loop items are the recording
host's passwd). On an unfixed build the replay prints the `Cat2/../` line.
The `secontext` half cannot be captured here at all - this box has no
`/sys/fs/selinux`, so real emits no `secontext` key and no `expected.out`
could pin it; `test/unit/path_info_key_order_test.cr` pins the order over a
probe that fakes an MLS-enabled host instead.

**Fix.** `PlaybookParser.resolve_include_path` builds its raw candidate from
the top of the role's tasks/ (or handlers/) tree. `BasePlugin#add_path_info`
inserts `secontext` before `size`, and every plugin's explicit wire-key order
(`file`, `copy`, `template`, `assemble`, `get_url`, `tempfile`, `ini_file`,
`json_file`, `wait_for`, `archive`, `unarchive`, `uri`) lists it in that
position, so a registered result on an SELinux host keeps real's order - the
keys are absent on a non-SELinux host and the reorder skips them.
