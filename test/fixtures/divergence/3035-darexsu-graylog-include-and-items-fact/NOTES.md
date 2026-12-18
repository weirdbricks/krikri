# #3035 - darexsu.graylog: `./tasks/...` include path and dict.items() fact warning

- Issue: https://github.com/weirdbricks/krikri/issues/3035
- Role: `darexsu.graylog` (ubuntu host, round `logs___1797606787`)
- Class: output differs

**What diverged.**

1. `tasks/main.yml`'s `include_tasks: "./tasks/01_Graylog_install_{{ ansible_os_family }}.yml"`
   and `"./tasks/02_Graylog_config.yml"` printed `<role>/tasks/./...` on krikri
   where real printed `<role>/tasks/...`. `DataLoader.path_dwim_relative`
   builds its first candidate raw (`os.path.join(role_path, "tasks", source)`),
   which misses `<role>/tasks/./tasks/...`, and every later candidate goes
   through `unfrackpath` (abspath), including the role-root candidate
   `<role>/./tasks/...`, which real prints normalised. krikri raw-joined the
   role-root fallback too.
2. The template loop `{% for key, value in graylog_config.data.items() %}`
   renders the `http_bind_address` leaf whose value reads
   `ansible_default_ipv4.address`. Real prints the INJECT_FACTS_AS_VARS
   warning at that leaf's declaration (`defaults/main.yml:38:24`); krikri's
   template probe tracked the method name `items` as a dict member subscript,
   so the read path `data.items` matched no leaf and stayed silent.

**Fixture.** The role's own `defaults/main.yml` and `templates/server_conf.j2`
are kept verbatim so the Origin's line/column (38:24) matches the round. The
role's `tasks/main.yml` keeps the two `./tasks/...` include_tasks: lines; its
merge block, dependency roles, `service_facts` and final `service` task need
host state and are trimmed. `01_Graylog_install_Debian.yml` is a debug
placeholder (real installs packages) and `02_Graylog_config.yml`'s template
dest is adapted to `{{ playbook_dir }}/server.conf` with owner/group/notify
dropped (real writes `/etc/graylog/server/server.conf` as root).

**Fix.** `PlaybookParser.resolve_include_path` raw-joins only the role's
tasks/handlers tree root candidate, normalising the role-root fallback.
`TemplateActionPlugin#materialized_receiver` treats `.items()`/`.values()`
as whole-container reads (`.keys()` stays narrowed), matching ansible's
lazy container rendering.
