# 2225 - a nested whitespace-control template value collapsed to one marker

- Issue: https://github.com/weirdbricks/krikri/issues/2225
- Role: `andrewrothstein.docker_cli_plugin` (ubuntu), round round29937001,
  krikri 0.9.3387.

## What diverged

The role's `Downloading ...` task name references `docker_cli_plugin_url`,
whose own value is a template over `docker_cli_plugin_exe` - a folded value
that carries Jinja whitespace-control tags:

```yaml
docker_cli_plugin_exe: >-
  {{ docker_cli_plugin_name }}-
  {%- if docker_cli_plugin_v_dot %}v{{ docker_cli_plugin_ver }}.{%- endif -%}
  {{- docker_cli_plugin_platform }}
```

Nothing the role reads is defined, so the name banners one
`<< error N - '...' is undefined >>` marker per failing value, and real
ansible numbers them innermost context first: `arch_map` (through
`docker_cli_plugin_platform`) is error 1, `name` (the exe value's own) error
2, `mirror`/`ver` (the url value's own) errors 3 and 4, and the destination
value's `name`/`ver` errors 5 and 6.

krikri never parsed past the `{%- if` tag: the segmented renderer's keyword
scan saw `- if ...` and treated the value as an undecidable construct, so the
whole exe value collapsed to a single marker (dropping the `-linux-` literal
and the nested `arch_map` error entirely) and the surviving errors renumbered
1..5. Real printed 1792 B of PLAY RECAP-adjacent output where krikri printed
1151 B.

## Fix

Whitespace-control markers are resolved before the chunk-wise render
(`strip_jinja_whitespace_control` in
`src/krikri/task_executor/executor_display_misc.cr`): the `-`/`+` is removed
from the tag and the template whitespace it trims is dropped, so the tag
parses like any other and a bare `{{- x }}` takes the bare-reference path.

## Case

The role's failing `Downloading ...` task, verbatim, plus the role's
`vars/main.yml` and `defaults/main.yml` unmodified. The role's `Mkdirs` task
is left out because it asks for root that the capture host does not grant,
and the failing task itself dies while finalizing its args (the role defines
no `docker_cli_plugin_checksums`), so nothing is downloaded and no host state
changes.
