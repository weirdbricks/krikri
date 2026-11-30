# christiangda.awscli_configure: the from_yaml input deprecation was missing

- issue: #2089 (https://github.com/weirdbricks/krikri/issues/2089)
- role: christiangda.awscli_configure (rocky), round `logs___1796038575`
- tasks: Deploy "credentials" file using template,
  Deploy "config" file using template
  (`roles/christiangda.awscli_configure/tasks/main.yml`, verbatim apart from
  the owner/group arguments and the play's `become: true`)
- divergence: both engines wrote the same two files and reported the same
  recap, but real's stderr carried two `[DEPRECATION WARNING]` blocks krikri
  never printed - `The from_yaml filter ignored non-string input of type
  'list'`, Origin'd at the two values in `vars/main.yml:29:5` and `:25:5`.

## What diverged

`templates/aws/credentials.j2` and `templates/aws/config.j2` pipe
`awscliconf_valid_credentials_file` / `awscliconf_valid_config_file` through
`| from_yaml`. Those vars are templates over `awscliconf_default_files[...]`,
so at render time the filter receives an already-structured LIST, not YAML
text. ansible-core 2.21's `from_yaml` keeps such a value untouched but warns:
`display.deprecated(..., obj=data)` - the Origin being the value's own tag,
which is the YAML node the list was loaded from
(`vars/main.yml:29:5` / `:25:5`), printed with the usual 3-line excerpt and
`^ column 5` caret. krikri's filter returned the value silently, so the
role's transcript lost both blocks.

## Corpus fit

The play runs the role's two template tasks with the role's own templates and
`vars/main.yml` verbatim, so real's Origins are the role's real line numbers.
`owner`/`group` are dropped: they would fail for whoever replays the case
(the role runs as root against a real host), and the divergence is the
deprecation trailer, not file ownership. `awscliconf_files: ""` is the
role's default and keeps the conditional on the same branch.

`expected.out` is real ansible-core 2.21.6's transcript, captured with
`bin/krikri-capture-case test/fixtures/divergence/2089-christiangda-awscli-configure-from-yaml-deprecation`,
never from krikri's own output.

## Fix

`VarSubstitutor` keeps a per-fiber record of the variable values a templating
operation resolved (name, raw text and prepared value);
`emit_non_string_filter_deprecation` matches the value a filter received back
to that record and prints the defining Origin block, or `<unknown>` plus the
value's Python repr when nothing matches (real's shape for an untagged
literal or a derived value). The record spans a whole `template:` render -
its eager scope preparation and the engine's later render are one templating
operation to real - and one `substitute()`/expression evaluation elsewhere.
