# #3616 - vars_files path templating context

- Issue: https://github.com/weirdbricks/krikri/issues/3616
- Task: vars_files paths template against extra vars and magic vars
  (playbook_dir included, magic wins over -e), see values merged from
  earlier vars_files entries, and never see registered/set_fact/include_vars
  or rescue failure vars. The playbook_dir `-e` collision pins magic's rank
  above extra vars.

**What diverged.** load_vars_files built its templating base from
base_context_a_for + base_context_b_for (which then omitted extra/magic and
included runtime stores) and never overlaid earlier vars_files data. It now
builds the real get_vars vars_files stage: role defaults + host vars +
facts + play vars, overlays each loaded file into that base, then overlays
extra vars and magic (fill-only identity, overwrite magic keys).
