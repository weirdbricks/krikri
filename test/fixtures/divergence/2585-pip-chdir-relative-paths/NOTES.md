# #2585 - pip ran every command from the playbook directory, not pip's own cwd

- Issue: https://github.com/weirdbricks/krikri/issues/2585
- Found by: kpg-playbook discovery, pip rows signature `b7ef2d35810d`
  (`kpg_playbook` in the krikri-role-tester stats db: `000134-pip-happy.yml`
  and the `Jinja on virtualenv_site_packages` chaos playbook)
- Class: output gap - pip's working directory (`chdir`, default
  `tempfile.gettempdir()`) was ignored

## What diverged

`ansible/modules/pip.py` sets `chdir = tempfile.gettempdir()` when the task
gives none and passes it as `cwd=` to EVERY `module.run_command` it makes:
the `virtualenv_command` creation, the `pip list --format=freeze` probes and
the `install`/`uninstall` itself. A relative path pip is handed - a
`requirements:` file, most visibly - therefore resolves against `/tmp`, not
against the directory the engine happens to run in.

krikri only added a `cd` when the task set `chdir:`, so pip ran in the
plugin process's own cwd (the playbook directory for a local connection) and
opened a relative requirements file real ansible never sees. Real then fails
with pip's own `ERROR: Could not open requirements file` on stderr (the
`[ERROR]: Task failed: Module failed:` line with an empty msg - the signature
the discovery rows were filed under) while krikri reported changed, or the
reverse when the file only exists under `/tmp`.

The same pip.py block decides two things this case also pins:

- `if env and chdir: env = os.path.join(chdir, env)` - a RELATIVE
  `virtualenv:` is created under the task's `chdir`, not beside the playbook.
  krikri used to create it beside the playbook and then run
  `relvenv/bin/pip3` from `chdir`, which could not even find its own pip.
- `_get_pip`'s virtualenv branch probes `<venv>/bin/pip3` then
  `<venv>/bin/pip` for existence AND executability and fails with
  `Unable to find pip in the virtualenv, <env>, under any of these names:
  pip3, pip. Make sure pip is present in the virtualenv.` krikri tried to run
  the missing binary and reported the shell's exec failure instead.

## Case

The playbook runs three pip shapes against the real venv command
(`/usr/bin/python3 -m venv`, no network needed):

1. `requirements: reqs.txt` (a file that exists beside the playbook, so only
   pip's cwd decides whether it is found) into a fresh venv - real's failure;
2. `chdir:` plus a relative `virtualenv:` - the venv must be created under
   the chdir and the task must converge (`changed`);
3. a staged venv with `bin/activate` but no pip - real's `Unable to find pip
   in the virtualenv` failure.

`expected.out` is real ansible-core 2.21.6's transcript, captured with
`bin/krikri-capture-case test/fixtures/divergence/2585-pip-chdir-relative-paths`,
never from krikri's own output.
