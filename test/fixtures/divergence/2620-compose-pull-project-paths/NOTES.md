# #2620 - docker_compose_v2_pull resolved the compose project path (and its `files:`) differently

- Issue: https://github.com/weirdbricks/krikri/issues/2620
- Class: `Module failed` verdict and the argv handed to `docker compose` -
  the project directory / compose files the module resolved.

## What diverged

Four shapes of the same root cause, all reproduced on current main against
real ansible-core 2.21.6 + community.docker 5.2.1:

| task | real ansible | krikri (before) |
| --- | --- | --- |
| `files: [<absolute path>]` | runs the pull with `--file <absolute path>` | `Cannot find Compose file "<absolute path>" relative to project directory "<project_src>"` |
| `project_src: project` (relative) | `--project-directory <cwd>/project` | `--project-directory project` |
| `project_src: ''` | `"<cwd>" does not contain compose.yaml, ...` | `one of the following is required: definition, project_src` |
| `project_src:` (null) | crash: `expected str, bytes or os.PathLike object, not NoneType` | `one of the following is required: definition, project_src` |

`cwd` is the module's working directory, i.e. the playbook directory of a
local run.

## Why

`community.docker`'s `BaseComposeManager.__init__` does
`self.project_src = os.path.abspath(parameters["project_src"])`, and its
`files:` loop does `os.path.join(self.project_src, file)` - an **absolute**
entry therefore wins outright, a relative or empty `project_src` is resolved
against the module's cwd and normalized. krikri repeated the string it was
given for `project_src` and built the compose-file path by concatenation,
stripping a leading `/` off the entry (`"#{project_src}/#{file.lchop("/")}"`),
so an absolute `files:` entry was looked up *inside* the project directory.

`required_one_of: [definition, project_src]` is `count_terms`, which
intersects the parameter NAMES: a `project_src:` carrying an explicit null
still satisfies it, and control then reaches `os.path.abspath(None)`, which is
the `expected str, bytes or os.PathLike object, not NoneType` crash. krikri's
hand-rolled gate treated the empty demoted value as "not given" and reported
the required_one_of error instead (the same for a null `definition:`).

## Case

`playbook.yml` is a hand-written play (the round that filed #2620 hit the
`#2507`/`#2508` argument-validation bugs instead - see those cases - so this
review found these shapes by static diff against
`plugins/modules/docker_compose_v2_pull.py`). `docker-stub` is the case's
input: the module shells out to `docker`, so the case ships a fake CLI that
answers the two probes (`version --format '{{ json . }}'`, then
`compose version --format json` reporting 2.27.0, the text-progress CLI) and
echoes the pull invocation on stdout, which pins the argv the module built
(`--project-directory`, `--file`, `--progress`). `project/` and `outside/`
hold the compose files the tasks name.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6 (PATH pinned by the tool, so the stub is reached through
`docker_cli:` rather than a PATH entry).
