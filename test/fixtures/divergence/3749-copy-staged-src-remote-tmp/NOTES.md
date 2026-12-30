# 3749 - copy's staged src echo ignores configured remote_tmp

- Issue: https://github.com/weirdbricks/krikri/issues/3749
- Source: audit sweep of `src/krikri/base_plugin.cr` (engine), `copy` module
- Class: tier-1 structured output (registered `src` surface)

The copy action stages content under the shell plugin's `remote_tmp` option
(`ANSIBLE_REMOTE_TMP` / `ANSIBLE_REMOTE_TEMP` / `[defaults] remote_tmp` /
`ansible_remote_tmp`, default `~/.ansible/tmp`) and the module echoes that
path as `src`. `BasePlugin#staged_src_echo` hardcoded `~/.ansible/tmp`, so
with `ANSIBLE_REMOTE_TMP=/tmp/remotetmp` real reported
`/tmp/remotetmp/ansible-tmp-.../.source.txt` while krikri reported the
default-home path. The fix resolves the configured option controller-side,
ships it in the wire vars, and expands it on the target like
`_remote_expand_user` does.
