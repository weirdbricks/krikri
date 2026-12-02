# lean_delivery.jenkins_slave: a role's own module_utils shadows ansible-core's

- issue: #2217
- role: lean_delivery.jenkins_slave 2.1.0
- round dir: /home/labros/git_work/krikri-role-tester/logs___1796203491/lean_delivery_jenkins_slave
- phase: cold and warm (block 10, the PLAY RECAP block)
- task: `Install requirements` (the role's `package:` task)
- round versions: krikri 0.9.3377 (debug), ansible-playbook [core 2.21.6]

## Divergence

The role ships `module_utils/urls.py` - a vendored copy of an older
ansible-core `urls` module_utils, the usual way a role pinned itself against
the core it was written for. Real's AnsiballZ builder searches a role's own
`module_utils/` BEFORE ansible-core's, so that copy REPLACES core's inside the
payload of every module a task in the role runs. `package:` dispatches to the
platform module (`apt` on Debian, `dnf` on Rocky), whose payload does
`from ansible.module_utils.urls import fetch_file` - an import that now
executes the vendored file, and that file's own
`from ansible.module_utils._text import to_bytes, to_native, to_text` makes
ansible-core 2.21's shim deprecate all three names:

    [DEPRECATION WARNING]: Importing 'to_bytes' from 'ansible.module_utils._text' is deprecated. …
    [DEPRECATION WARNING]: Importing 'to_native' from 'ansible.module_utils._text' is deprecated. …
    [DEPRECATION WARNING]: Importing 'to_text' from 'ansible.module_utils._text' is deprecated. …

krikri's `package`/`apt`/`dnf` plugins are native, with no python payload to
import the vendored file with, so the block was missing entirely (ansible
1384 B, krikri 751 B in the round's PLAY RECAP block).

## Fix

`ModuleUtilsDeprecations` now knows which ansible-core module_utils files each
catalogued builtin module's real payload imports (`ansible.module_utils.urls`
for apt/apt_key/apt_repository/deb822_repository/dnf/get_url/rpm_key/unarchive/
uri, and for `package` through its platform module), and reads the role- or
playbook-shipped copy of such a file - the same tree
`PythonModuleRunner#collect_module_utils_files` already collects for python
module payloads - for its own deprecated `_text`/`_collections_compat`
imports, in the file's statement order. `TaskExecutor#finish_single_task`
attaches those to the task's result (console lines through the internal
`_ansible_core_deprecations` marker, `register` entries through
`deprecations`), which is the one funnel both the solo and the batched
execution paths pass through.

## Corpus fit

`playbook.yml` is the round's site.yml with the target adapted to localhost
and `roles/` is the role's `tasks/main.yml` trimmed to the `Install
requirements` task that triggered the warnings (the round's later tasks -
service, group, user - need root and a real jenkins master). The task keeps
the role's own package list and module, with `state: bogus` so the module's
argument validation fails AFTER its payload imported the vendored file and
BEFORE anything touches the host: the deprecation block real prints is the
same either way, and the case stays read-only. `roles/.../module_utils/urls.py`
is the role's file verbatim - real needs it to provide `fetch_file`, and its
`_text` import IS the trigger. `expected.out` was captured with
`bin/krikri-capture-case` from real ansible-core 2.21.6.
