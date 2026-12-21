# 3141 - ansible.builtin.find full byte-to-byte audit

- Issue: https://github.com/weirdbricks/krikri/issues/3141
- Class: find argument/filter parity against ansible-core 2.21.6

## What diverged

The audit against real ansible-core 2.21.6 found that find:

- did not run `os.path.normpath` on matched paths (`<dir>//tree/a` and
  `./a` stayed unnormalized), nor `expanduser`/`expandvars` on `paths:`;
- split comma-separated string patterns on whitespace and dropped blank
  entries, and comma-joined YAML list members (breaking a member containing
  a comma, and misreading a literal quoted bracketed string as JSON);
- did not resolve its `path`/`name`/`pattern`/`exclude`/`checksum`/
  `checksum_algo` aliases and never emitted Ansible's "Both option ... and
  its alias ... are set." warning;
- used Crystal `File.match?` for globs (no `[!seq]` negation), rejected no
  invalid regex/mode at path level, implemented only an `=`-only symbolic
  mode parser, and treated `mode: ''` as a filter instead of no filter;
- crashed the plugin on an invalid regex instead of skipping the search
  path with Python's `re.error` wording, and silently ignored invalid
  symbolic modes;
- reported the pre-2.21 "Failed to read the file ..." decode wording
  instead of 2.21.6's `Failed to decode the file '<path>' with encoding:
  utf-8 (Python default)`;
- recorded a checksum read failure as an omitted field instead of
  abandoning the search path, and treated checksum aliases as unset;
- checked `limit` only after matches instead of after every lstat'd entry,
  so a next search path's first non-matching entry did not stop the walk at
  the same `examined` count;
- did not evaluate pattern/mode/contains filters in real's per-branch order
  (e.g. an invalid regex under `file_type: directory` with no directories
  must not fail).

## Fix

`plugins/find.cr`, `PluginHelpers::FindModeFilter` (full chmod symbolic
grammar + umask + Python `int(mode, 8)`/`S_IMODE` semantics),
`PluginHelpers::PythonFnmatch` (CPython fnmatch.translate port),
`PluginHelpers::PythonPath.normpath`, and native list/mode wire handling
for find in the parser/executor. `expected.out` is
`bin/krikri-capture-case` on ansible-core 2.21.6.
