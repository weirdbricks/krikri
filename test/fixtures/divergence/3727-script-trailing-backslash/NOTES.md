# #3727 - script: malformed quoting (trailing backslash) fails like Python shlex

- Issue: https://github.com/weirdbricks/krikri/issues/3727
- Class: krikri `script` action / `Shell.shlex_split` quoting parity

**Verified against real ansible-playbook 2.21.6.** `script.py` calls
`shlex.split(raw_params.strip())`; Python raises
`ValueError: No escaped character` for a trailing backslash, which real
reports as `Task failed: No escaped character`. Krikri's tokenizer dropped
the trailing backslash and ran the staged path with it attached, failing
with `rc=127` instead. The same tokenizer also accepted unterminated
single/double quotes and silently ran truncated commands.

`expected.out` was captured with `bin/krikri-capture-case` from
ansible-core 2.21.6, never from krikri.
