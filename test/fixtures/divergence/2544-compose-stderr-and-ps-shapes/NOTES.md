# #2544 - compose's event parser read coloured lines real never parses, and
# `compose ps` never got `--no-trunc`

- Issue: https://github.com/weirdbricks/krikri/issues/2544
- Modules: `community.docker.docker_compose_v2` and
  `community.docker.docker_compose_v2_pull` (one shared module_utils,
  `_compose_v2.py`: `parse_events` / `parse_json_events` /
  `list_containers_raw`)
- Class: output gap (module warnings missing, a spurious `changed`/action,
  and a truncated `containers[].ID`)

## What diverged

**1. The stderr event parser.** On this host `docker` is podman's shim,
which colours the compose provider's banner and its own progress lines
even under `--ansi never`. Real ansible's transcript for a compose task
then carries

    [WARNING]: Cannot parse event from line: '\x1b[4m>>>> Executing external compose provider ...'

one warning per line no pattern matched, and the result's `warnings`
list repeats them. krikri printed none of those, and, worse, its parser
STRIPPED the ANSI escapes before matching, so a coloured
`\x1b[0m Network <p>_default  Creating` line became a parseable event:
krikri reported `changed: true` and an extra
`{"what":"network","id":"<p>_default","status":"Creating"}` action real
did not have. Check-mode runs diverge the same way through the second
parser warning (`Event line is missing dry-run mode marker: ...`) that
the shim's unmarked lines trigger, and a Compose >= 2.29 host diverges
through `parse_json_events`' `Cannot parse event from non-JSON line:`.

`parse_events` matches each stderr line EXACTLY as the CLI wrote it
(`to_text(line_b.strip())`, never colour-stripped); a line that matches
nothing is dropped from the events and reported through
`_warn_unparsable_line`/`_warn_missing_dry_run_prefix`, whose text
embeds the line's PYTHON repr (`{line!r}` - `repr()` of a str, or of a
bytes line for the JSON parser, so an ANSI escape arrives as `\x1b` and
the JSON one carries a `b` prefix). krikri's `clean_event_line` stripped
`\e[...m` first - a deliberate parity break recorded in the old comment
- and never emitted either warning.

**2. `containers[].ID`.** `docker_compose_v2` registers the containers
`compose ps --format json --all` returns (after `up`, `stop`, `down`,
...). Real appends `--no-trunc` when the Compose version is >= 2.23.0
(`list_containers_raw`, docker/compose#11038), so `ID` is the full
64-hex id; krikri never passed the flag, so compose printed the
12-character prefix:

    real:   "ID": "d63d46a33d08924550679272e28d170172fd3b1b443ad139d73334aec27db2a1"
    krikri: "ID": "f48330aa6f8c"        (before)

`_are_containers_stopped` uses the same `list_containers_raw` argv, so
krikri's hand-rolled `ps` call there was missing the flag too (no
visible effect on its verdict, but a different command).

## Fix

`src/krikri/plugin_helpers/compose_v2_base.cr` now stops stripping
escapes, tracks the dry-run marker per line and emits real's two
text-mode warnings plus the JSON-mode non-JSON-line warning, with a
faithful Python `str`/`bytes` repr (`python_repr`/`python_bytes_repr`).
The one parser warning left out is the malformed-JSON one, whose text
embeds `json.JSONDecodeError`'s own message; such a line stays silent
rather than warning with wording real never prints.

`plugins/docker_compose_v2.cr` builds the `list_containers_raw` argv
once (`list_containers_args`, `--no-trunc` on Compose >= 2.23.0) and
uses it for both `list_containers` and `containers_all_stopped?`.

## Case

A docker stub answers the two version probes (2.27.0, i.e. text events,
and 2.30.0 for the `--progress json` half), replays recorded stderr
lines - a coloured provider banner, a coloured event line, a plain event
line and a plain non-event line - and returns the full container id only
when `--no-trunc` was passed. That exercises all three parser warnings
and the `containers[].ID` shape without a daemon, and the coloured event
line pins the action real never reported.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6 + community.docker 5.2.1.
