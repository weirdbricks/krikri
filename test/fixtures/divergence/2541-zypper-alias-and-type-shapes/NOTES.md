# #2541 - zypper's pre-probe surface: alias resolution, name/choice types, ~ prefix, unchanged shape

- Issue: https://github.com/weirdbricks/krikri/issues/2541
- Playbook: kpg-playbook discovery stats (zypper divergent in 5 of 31
  cases, 16.1%); the task shapes below are the generated zypper matrix's
  pre-probe branches, verified one by one against real ansible-core
  2.21.6 + community.general 12.5.0 on a host with no zypper binary.
- Class: output text / structured result - several tasks fail (or
  answer ok) differently before any package work exists

**What diverged.** Against real ansible 2.21.6 (live-verified, `--check`,
no zypper on PATH):

- `name: ''` + `pkg: foo` probes and fails missing-executable (the alias
  overwrites the canonical key); the old port read `name` first, saw an
  empty list, and answered ok without probing.
- `update_cache: false` + `refresh: true` resolves to update_cache=true
  (alias wins); the old port OR-ed the spellings for its refresh probe
  but read the canonical false everywhere else.
- `name: ~` fails `argument 'name' is of type NoneType and we were
  unable to convert to list: ...`; `name: {a: b}` fails the dict
  variant. The old port answered "missing required arguments: name"
  for the null and probed for the dict.
- `state: ~` fails `value of state must be one of: ..., got: ` (empty);
  `state: [present]` fails with `got: ['present']`. The old port
  treated a null state as the `present` default and a list state as its
  comma-joined text (which happens to pass choices).
- `name: '~foo'` with `state: absent` probes (a removal spec); the old
  port stripped whitespace, saw no +/- prefix, re-prefixed with `+`,
  and refused it with "Can not combine '+' prefix ...".
- An empty name answers ok carrying real's exit_json keys
  (`rc/name/state/update_cache`); the old port answered a bare
  `{changed: false}`.
- Both-spellings tasks carry `Both option ... and its alias ... are
  set.` warnings on every result; the old port emitted none.

**Why krikri had it wrong.** `plugins/zypper.cr` hand-rolled its
argspec checks in canonical-key order without `_handle_aliases`, read
name through the demoted string params (losing null/container types),
defaulted a demoted-empty state to `present`, stripped names before
prefixing (losing `~`), and its no-op success carried none of main()'s
exit_json keys. Real's order (arg_spec.py) is: aliases, required,
types in spec order, values (choices), unsupported last; main() then
filters empty names and echoes the filtered list.

**Fix.** The plugin resolves aliases first (warning on both-spelled
pairs, attached to every result), type-checks name as list-of-str
(null/dict wordings, member coercion for requested_names), runs
state/type through check_type_str + choices (null -> empty got:,
containers Python-repr), ports split_name_version (~ -> -), and
answers the unchanged exit_json shape on its no-op paths. The
post-probe package work stays unported (see the plugin header): on a
host WITH zypper this port still answers unchanged where real reports
the work - that half needs a live SUSE host and is recorded in
`live/cases.txt`.

**Fixture.** `expected.out` was captured with `bin/krikri-capture-case`
from real ansible-core 2.21.6 plus community.general 12.5.0 (the
version this plugin's argument_spec is ported from; the capture ran
with `ANSIBLE_SITE_PACKAGES` pointed at a tree symlinking the pinned
collection beside the 2.21.6 `ansible/` package, since the tool's
scratch HOME hides `~/.ansible/collections`). Nothing mutates the
host: --check, no zypper binary, every task either fails validation,
is refused, probes for the missing executable, or answers the empty
no-op. Input files are 0644 (the replay's scratch modes depend on it).
