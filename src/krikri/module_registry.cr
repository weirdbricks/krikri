module Krikri
  class PlaybookParser
    # Legacy action-directive keywords (`action:`/`local_action:` and
    # their FQCN spellings) - parsed as free-form module directives, not
    # module names (see parse_task). Deliberately NOT in SPECIAL_KEYS:
    # they have to be captured as the task's module key to be rewritten.
    ACTION_DIRECTIVE_KEYS = Set{
      "action", "ansible.builtin.action", "ansible.legacy.action",
      "local_action", "ansible.builtin.local_action", "ansible.legacy.local_action",
    }

    # Implemented plugins, keyed by canonical FQCN (mostly
    # ansible.builtin.*; non-core collections use their own namespace).
    # `json_file` and `github_release_install` are krikri's own extensions
    # (issues #1835, #3790). A Set: it is membership-tested once per task
    # in parse_task and again in validate.
    AVAILABLE_PLUGINS = Set{
      "ansible.builtin.copy",
      "ansible.builtin.template",
      "ansible.builtin.file",
      "ansible.builtin.lineinfile",
      "ansible.builtin.replace",
      "ansible.builtin.service",
      "ansible.builtin.systemd",
      "ansible.builtin.hostname",
      "ansible.builtin.shell",
      "ansible.builtin.apt",
      "ansible.builtin.dnf",
      # dnf5: libdnf5-backed successor to dnf (ansible-core 2.19). A
      # distinct module with no backend-selection option, so its own
      # plugin binary rather than a use_backend branch (plugins/dnf5.cr).
      "ansible.builtin.dnf5",
      "ansible.builtin.yum",
      "ansible.builtin.package",
      "ansible.builtin.debug",
      "ansible.builtin.command",
      "ansible.builtin.setup",
      # gather_facts: also callable as a task action (delegates to setup
      # with the task's gather_subset/gather_timeout/fact_path/filter).
      # Registered with its own plugin binary (same FactsGatherer body as
      # setup) so the task's _module_name echoes the invoked spelling and
      # the registry cross-check spec's binary pairing stays uniform
      # (plugins/gather_facts.cr).
      "ansible.builtin.gather_facts",
      # facts: the binary (plugins/facts.cr) backs the engine's own gather
      # path, so the entry pairs with it for the registry cross-check spec.
      # A TASK naming `facts:` is refused at parse time like ansible-core
      # 2.21.6 (REMOVED_MODULE_TOMBSTONES below is consulted ahead of
      # resolution) - real aborts the whole playbook with rc=4, even behind
      # `when: false` (issues #3114, #3116). Direct binary coverage lives in
      # test/integration/facts_test.cr.
      "ansible.builtin.facts",
      "ansible.builtin.package_facts",
      # mount_facts: ansible-core 2.18 successor to setup's ansible_mounts
      # (plugins/mount_facts.cr).
      "ansible.builtin.mount_facts",
      "ansible.posix.selinux",
      # patch (issue #2484): applies a patch with GNU patch; src: comes from
      # the role's files/ dir unless remote_src: is true (controller-side
      # staging is TaskExecutor#stage_patch_src). See plugins/patch.cr.
      "ansible.posix.patch",
      # synchronize (0.9.916): rsync-wrapper module; controller-side by
      # nature (see SynchronizeActionPlugin's comment) - listed here plus
      # its plugin binary so the task is not dropped at parse time.
      "ansible.posix.synchronize",
      "community.general.pam_limits",
      "community.general.apache2_module",
      "community.general.capabilities",
      "community.general.make",
      "ansible.builtin.user",
      "ansible.builtin.group",
      "ansible.builtin.git",
      "ansible.builtin.pip",
      # gem lives in community.general, never in ansible-core; registered
      # under its canonical FQCN.
      "community.general.gem",
      "ansible.builtin.cron",
      # cronvar lives in community.general (community.general.cronvar is
      # the canonical FQCN; ansible.builtin.cronvar is a builtin-runtime
      # redirect). Both spellings resolve to the same plugin binary.
      "community.general.cronvar",
      "ansible.builtin.cronvar",
      "ansible.posix.acl",
      # ansible.builtin.acl: acl lives in ansible.posix, and ansible-core's
      # builtin runtime redirects the builtin spelling there. Both spellings
      # resolve to the same plugin binary.
      "ansible.builtin.acl",
      "ansible.posix.authorized_key",
      # ansible.builtin.authorized_key: ansible-core's builtin runtime
      # redirects the legacy core spelling to ansible.posix.authorized_key.
      # Both spellings resolve to the same plugin binary.
      "ansible.builtin.authorized_key",
      "ansible.builtin.stat",
      "ansible.builtin.find",
      "ansible.builtin.getent",
      "community.general.archive",
      "ansible.builtin.unarchive",
      "ansible.builtin.yum_repository",
      "ansible.builtin.apt_repository",
      "ansible.builtin.apt_key",
      "ansible.builtin.rpm_key",
      "ansible.posix.seboolean",
      "community.general.seport",
      # sefcontext: persistent SELinux file-context mapping via
      # `semanage fcontext` (plugins/sefcontext.cr).
      "community.general.sefcontext",
      # xml: xpath-based XML file editor (plugins/xml.cr). Bare `xml:`
      # resolves only inside a `collections:` scope.
      "community.general.xml",
      "ansible.builtin.deb822_repository",
      "ansible.posix.mount",
      # ansible.builtin.mount: mount lives in ansible.posix, and ansible-core's
      # builtin runtime redirects the legacy core spelling there (same shape
      # as ansible.builtin.authorized_key above).
      "ansible.builtin.mount",
      "ansible.posix.sysctl",
      # ansible.builtin.sysctl: sysctl lives in ansible.posix, and
      # ansible-core's builtin runtime redirects the builtin spelling there.
      "ansible.builtin.sysctl",
      "community.general.ufw",
      "ansible.posix.firewalld",
      # firewalld_info: read-only companion to firewalld, gathering zone
      # state over D-Bus into a registered `firewalld_info` dict
      # (plugins/firewalld_info.cr).
      "ansible.posix.firewalld_info",
      "ansible.builtin.iptables",
      "ansible.builtin.debconf",
      "ansible.builtin.async_status",
      "community.docker.docker_image",
      "community.docker.docker_network",
      "community.docker.docker_network_info",
      "community.docker.docker_container",
      # docker_volume (issue #1611): volume management
      # (plugins/docker_volume.cr).
      "community.docker.docker_volume",
      # docker_compose_v2 drives the `docker compose` v2 CLI
      # (plugins/docker_compose_v2.cr).
      "community.docker.docker_compose_v2",
      # docker_compose_v2_pull (issue #2502): runs `docker compose pull`
      # (plugins/docker_compose_v2_pull.cr).
      "community.docker.docker_compose_v2_pull",
      "community.mysql.mysql_db",
      "community.mysql.mysql_user",
      "community.mysql.mysql_info",
      "community.mysql.mysql_query",
      # dev-sec's mysql_hardening writes every mysql module under the
      # ansible.mysql.* namespace - a distinct real collection, so these
      # entries are needed alongside community.mysql.*; the FQCN-stripping
      # regex maps both prefixes to the same plugin binary.
      "ansible.mysql.mysql_db",
      "ansible.mysql.mysql_user",
      "ansible.mysql.mysql_info",
      "ansible.mysql.mysql_query",
      "community.postgresql.postgresql_db",
      "community.postgresql.postgresql_user",
      "community.postgresql.postgresql_privs",
      # postgresql_query: arbitrary SQL over the shared crystal-pg wire
      # protocol connection (plugins/postgresql_query.cr).
      "community.postgresql.postgresql_query",
      "community.crypto.openssl_dhparam",
      "community.crypto.openssl_privatekey",
      "community.crypto.openssl_csr",
      "community.crypto.x509_certificate",
      "community.crypto.openssl_pkcs12",
      "community.crypto.openssh_keypair",
      # Read-only/generator half of the collection; openssl_publickey
      # completes the key-generation family.
      "community.crypto.openssl_privatekey_info",
      "community.crypto.x509_certificate_info",
      "community.crypto.openssl_publickey_info",
      "community.crypto.openssl_csr_info",
      "community.crypto.openssl_publickey",
      "community.crypto.get_certificate",
      "community.general.modprobe",
      # kernel_blacklist: `blacklist <module>` entry management in
      # /etc/modprobe.d/ (plugins/kernel_blacklist.cr).
      "community.general.kernel_blacklist",
      "community.general.pamd",
      "community.general.htpasswd",
      "community.general.ini_file",
      # json_file (issue #1835): a krikri EXTENSION, not an Ansible module
      # (real ansible-playbook fails with "couldn't resolve module/action").
      # Deliberately registered under the BARE name (never shadows a real
      # module) rather than a fabricated FQCN. See plugins/json_file.cr.
      "json_file",
      # github_release_install (issue #3790): a krikri EXTENSION, not an
      # Ansible module (real ansible-playbook fails with "couldn't resolve
      # module/action"; community.general.github_release only RESOLVES a
      # release/asset URL - it does not download, unpack or install).
      # Deliberately registered under the BARE name (a name verified unused
      # by ansible-core, community.general and the Galaxy namespaces we
      # care about, so it can never shadow a real module) rather than a
      # fabricated FQCN. See plugins/github_release_install.cr.
      "github_release_install",
      "community.general.timezone",
      # ansible.builtin.timezone: timezone lives in community.general, and
      # ansible-core's builtin runtime redirects the old core spelling there.
      "ansible.builtin.timezone",
      # ansible.builtin.homebrew (issue #777): ansible-core's builtin runtime
      # redirects the builtin spelling to community.general.homebrew and RUNS
      # it (plugins/homebrew.cr). Canonical FQCN also registered (#2472).
      "ansible.builtin.homebrew",
      # community.general.homebrew (issue #2472): canonical FQCN for the
      # same plugins/homebrew.cr binary as ansible.builtin.homebrew above.
      "community.general.homebrew",
      # homebrew_cask (issue #1587): ansible-core's builtin runtime redirects
      # the builtin spelling to community.general.homebrew_cask and RUNS it.
      # Both spellings reach plugins/homebrew_cask.cr (#2472).
      "ansible.builtin.homebrew_cask",
      "community.general.homebrew_cask",
      # osx_defaults (issue #2238): ansible-core's builtin runtime redirects
      # the bare spelling to community.general.osx_defaults and RUNS it.
      # Only the FQCN is listed; the bare spelling resolves through the
      # community.general prefix strip. See plugins/osx_defaults.cr.
      "community.general.osx_defaults",
      "community.general.npm",
      # redis (issue #2229): redis config management, including check mode
      # (plugins/redis.cr).
      "community.general.redis",
      # dconf (issue #2391): GNOME dconf database editing. Only the FQCN is
      # listed; bare `dconf:` resolves through the community.general prefix
      # strip. See plugins/dconf.cr.
      "community.general.dconf",
      "community.general.alternatives",
      # ansible.builtin.alternatives: alternatives lives in community.general,
      # and ansible-core's builtin runtime redirects the old core spelling there.
      "ansible.builtin.alternatives",
      "community.general.filesystem",
      # lvol: LVM logical volume management, registered under both FQCNs seen
      # in the wild; both strip to the same `lvol` plugin binary.
      "ansible.builtin.lvol",
      "community.general.lvol",
      # parted and lvg: disk partition and LVM volume-group management.
      # See plugins/parted.cr and plugins/lvg.cr.
      "community.general.parted",
      "community.general.lvg",
      # snap (issue #1775): Ubuntu's package manager; supports check mode and
      # RUNS under --check (plugins/snap.cr).
      "community.general.snap",
      # zfs (issue #2531): full port whose constructor probes
      # get_bin_path("zfs"/"zpool", required=True) (plugins/zfs.cr).
      "community.general.zfs",
      # zypper (issue #1850): argument-validation + probe surface;
      # get_bin_path("zypper", required=True) probe (plugins/zypper.cr,
      # KNOWN_MISSING.md).
      "community.general.zypper",
      # zypper_repository (issue #2636): whole module, including
      # get_zypper_version's get_bin_path probe and the check-mode gate
      # (plugins/zypper_repository.cr, KNOWN_MISSING.md).
      "community.general.zypper_repository",
      # rabbitmq_plugin (issues #2228, #2631): whole module port, including
      # the get_bin_path("rabbitmq-plugins", required=True) probe
      # (plugins/rabbitmq_plugin.cr, KNOWN_MISSING.md).
      "community.rabbitmq.rabbitmq_plugin",
      # dnf_config_manager (issue #2424): drives the /usr/bin/dnf CLI only,
      # so plugins/dnf_config_manager.cr is a full port.
      "community.general.dnf_config_manager",
      # composer (issue #1797): supports check mode (passes --dry-run when
      # supported); see plugins/composer.cr.
      "community.general.composer",
      # ansible.builtin.composer: ansible-core's builtin runtime redirects the
      # builtin spelling to community.general.composer and runs it.
      "ansible.builtin.composer",
      # deploy_helper (issue #2003): ansible-core 2.21 moved the module to
      # community.general; both spellings reach plugins/deploy_helper.cr.
      "community.general.deploy_helper",
      "ansible.builtin.deploy_helper",
      # dpkg_divert: Debian file-diversion management via dpkg-divert;
      # the --version probe fails cleanly on non-Debian hosts.
      "community.general.dpkg_divert",
      # locale_gen: Debian/Ubuntu locale generation (/etc/locale.gen +
      # locale-gen on the target).
      "community.general.locale_gen",
      # flatpak and flatpak_remote (issue #1774): flatpak drives the
      # list/install/update/uninstall family, flatpak_remote the
      # remote-add/remote-list/remote-modify/remote-delete commands
      # (plugins/flatpak.cr, plugins/flatpak_remote.cr).
      "community.general.flatpak",
      "community.general.flatpak_remote",
      # mail: SMTP mail sending with MIME multipart - see plugins/mail.cr
      # for the smtplib semantics it reproduces.
      "community.general.mail",
      # virt_net: libvirt network management via the virsh CLI. Registered
      # bare (community.libvirt is not in simple_plugin_name's strip list)
      # with the FQCN mapped through MODULE_ALIASES.
      "virt_net",
      # virt_pool (issue #1360): libvirt storage-pool management via the
      # virsh CLI (`command: list_pools` in check mode).
      "virt_pool",
      # nsupdate: RFC2136 dynamic-DNS record management - native wire-format
      # + TSIG port (no dnspython); talks to a real DNS server.
      "community.general.nsupdate",
      # easy_install: legacy Python library installs via easy_install,
      # virtualenv support included; install-only like the Ansible module.
      "community.general.easy_install",
      # cpanm: Perl module installs (systemli.spamassasin's DMARC plugin).
      "community.general.cpanm",
      # mysql_variables: MySQL/MariaDB global variable query/set over the
      # shared wire-protocol connection (community.mysql. and ansible.mysql.
      # both strip to the same binary).
      "community.mysql.mysql_variables",
      # ansible.mysql.mysql_variables: community.mysql is a redirect-only
      # shell in ansible-core 2.21, which ships ansible.mysql.* names.
      "ansible.mysql.mysql_variables",
      # docker_login: registry authentication stored in the docker CLI's
      # config.json (validation/storage via `docker login`).
      "community.docker.docker_login",
      # current_container_facts: in-container detection fact module, reading
      # /proc/self/cpuset + /proc/self/mountinfo into
      # ansible_module_container_* facts.
      "community.docker.current_container_facts",
      # podman_image: podman image pull/remove. containers.podman has its own
      # prefix strip in PluginManager.simple_plugin_name.
      "containers.podman.podman_image",
      # podman_container (issues #1156, #3148): full 1.17.0 port - argument
      # validation, executable probe, image pull, container state machine,
      # quadlet/systemd writers (plugins/podman_container.cr).
      "containers.podman.podman_container",
      # iam_user_info: IAM user lookup over the signed Query API via
      # plugin_helpers/iam_api.cr (iam.amazonaws.com, Version 2010-05-08,
      # service "iam" - IAM is a global service).
      "amazon.aws.iam_user_info",
      "iam_user_info",
      # ansible.builtin.sysvinit (issue #900): SysV service management;
      # ports the required_one_of [['state', 'enabled']] check
      # (plugins/sysvinit.cr).
      "ansible.builtin.sysvinit",
      "ansible.builtin.service_facts",
      "ansible.builtin.slurp",
      # No plugins/reboot.cr - handled entirely on the controller by
      # TaskExecutor#execute_reboot (the process can't run on the target
      # while it reboots). Listed so the task is not dropped at parse time.
      "ansible.builtin.reboot",
      "ansible.builtin.set_fact",
      # add_host: controller-only action plugin mutating the run's in-memory
      # inventory (no plugins/add_host.cr, same as group_by/set_stats below).
      # See AddHostActionPlugin.
      "ansible.builtin.add_host",
      "ansible.builtin.get_url",
      "ansible.builtin.blockinfile",
      "ansible.builtin.uri",
      "ansible.builtin.assert",
      "ansible.builtin.fail",
      "ansible.builtin.wait_for",
      "ansible.builtin.wait_for_connection",
      "ansible.builtin.ping",
      "ansible.builtin.fetch",
      "ansible.builtin.pause",
      "ansible.builtin.script",
      "ansible.builtin.assemble",
      "ansible.builtin.tempfile",
      "ansible.builtin.known_hosts",
      # group_by/set_stats: controller-only (no plugins/*.cr binaries; see
      # TaskExecutor#execute_group_by/#execute_set_stats). Listed so the
      # tasks are not dropped at parse time.
      "ansible.builtin.group_by",
      "ansible.builtin.set_stats",
      "ansible.builtin.dpkg_selections",
      "ansible.builtin.subversion",
      "ansible.builtin.expect",
      "community.general.git_config",
      # ansible.builtin.git_config: ansible.builtin.-prefixed spelling of the
      # plugin above; simple_plugin_name strips both namespaces.
      "ansible.builtin.git_config",
      "community.general.sudoers",
      "community.general.dnf_versionlock",
      # yum_versionlock: add/delete package locks via the
      # yum-plugin-versionlock package. Registered bare alongside the FQCN;
      # both strip to the same `yum_versionlock` binary.
      "yum_versionlock",
      "community.general.yum_versionlock",
      "community.docker.docker_image_build",
      "amazon.aws.ec2_metadata_facts",
      # amazon.aws EC2 cluster sharing plugin_helpers/ec2_api.cr: ec2_key,
      # ec2_security_group, ec2_instance (plugin_helpers/ec2_instance.cr) and
      # the read-only lookups ec2_vpc_subnet_info/ec2_vpc_net_info/
      # ec2_ami_info (plugin_helpers/ec2_info.cr). Bare spellings reach these
      # through ansible-core's builtin-runtime redirects.
      "amazon.aws.ec2_key",
      "amazon.aws.ec2_security_group",
      "amazon.aws.ec2_instance",
      "amazon.aws.ec2_vpc_subnet_info",
      "amazon.aws.ec2_vpc_net_info",
      "amazon.aws.ec2_ami_info",
      "ec2_key",
      "ec2_security_group",
      "ec2_instance",
      "ec2_vpc_subnet_info",
      "ec2_vpc_net_info",
      "ec2_ami_info",
      # The arbitrary-Python-module runner's internal dispatch name - NOT a
      # module real playbooks call. Unresolved module names keep the
      # unavailable_module path; when PythonModuleRunner.find_source finds a
      # role-private `library/<name>.py`, TaskExecutor dispatches it to the
      # py_module plugin with the source embedded - see PythonModuleRunner.
      "ansible.builtin.py_module",
    }

    # Krikri-only extension modules invoked by a bare name. Real's loader
    # refuses bare names with no builtin-runtime redirect, but these have no
    # Ansible spelling at all; the bare name is their documented entry point.
    BARE_EXTENSION_MODULES = Set{"json_file", "github_release_install"}

    # Modules whose bare-string task arg is a raw command line, not
    # free-form key=value params - see the yaml.as_s? branch of
    # #parse_module_params. Matches ansible-core's FREEFORM_ACTIONS
    # (MODULE_REQUIRE_ARGS plus WIN_MOVED, add_internal_fqcns-prefixed)
    # because it also decides parse_kv's check_raw for the legacy k=v merge
    # deprecation (issue #2524).
    RAW_COMMAND_MODULES = {
      "command", "shell", "script", "raw",
      "win_command", "win_shell",
      "ansible.builtin.command", "ansible.builtin.shell",
      "ansible.legacy.command", "ansible.legacy.shell",
      "ansible.builtin.script", "ansible.legacy.script",
      "ansible.builtin.raw", "ansible.legacy.raw",
      "ansible.builtin.win_command", "ansible.builtin.win_shell",
      "ansible.legacy.win_command", "ansible.legacy.win_shell",
      "ansible.windows.win_command", "ansible.windows.win_shell",
    }

    # raw: is an action plugin with no module side - its run() hands the
    # command straight to the connection (ansible/plugins/action/raw.py's
    # _low_level_execute_command), so nothing is transferred to or run on
    # the target (issue #2795). TaskExecutor dispatches these names over the
    # transport directly (execute_raw_direct); the MODULE_ALIASES entry below
    # keeps name resolution and the shell-shaped argspec working, and
    # PluginManager's pre-upload pass skips them.
    RAW_ACTION_MODULES = {
      "raw", "ansible.builtin.raw", "ansible.legacy.raw",
    }

    # Ansible module aliases - a second FQCN (or bare name) resolving to the
    # exact same module, not merely a similarly-named one. `systemd_service`
    # is ansible-core 2.12's "correct" name; `systemd` remains a working
    # alias and both resolve to the same plugin binary. Checked before the
    # AVAILABLE_PLUGINS/legacy/redirect lookups below.
    MODULE_ALIASES = {
      "systemd_service"                 => "ansible.builtin.systemd",
      "ansible.builtin.systemd_service" => "ansible.builtin.systemd",
      "ansible.legacy.systemd_service"  => "ansible.builtin.systemd",
      # raw: has no krikri plugin binary; TaskExecutor runs it over the
      # connection itself (see RAW_ACTION_MODULES). The alias keeps the
      # shell-shaped argspec and name resolution working, but pre-upload must
      # never upload or execute the shell binary for a raw task (#2795).
      "raw"                 => "ansible.builtin.shell",
      "ansible.builtin.raw" => "ansible.builtin.shell",
      "ansible.legacy.raw"  => "ansible.builtin.shell",
      # ansible.mariadb's mariadb_db/mariadb_user are byte-identical forks of
      # community.mysql's mysql_db/mysql_user, so they alias straight onto the
      # existing plugin binaries. Unconditional like every MODULE_ALIASES
      # entry: real only resolves them where ansible.mariadb is installed and
      # refuses all four at playbook load without it (issue #499), but krikri
      # does not depend on what the controller has installed.
      "mariadb_db"                   => "community.mysql.mysql_db",
      "mariadb_user"                 => "community.mysql.mysql_user",
      "ansible.mariadb.mariadb_db"   => "community.mysql.mysql_db",
      "ansible.mariadb.mariadb_user" => "community.mysql.mysql_user",
      # openssl_certificate is x509_certificate's old name (ansible-core
      # <= 2.9, moved to community.crypto, then FQCN redirect removed in
      # community.crypto 2.0.0; ansible-core's builtin runtime still redirects
      # bare/builtin/legacy spellings there). The builtin-runtime spellings
      # stay permissive; the community.crypto.openssl_certificate entry below
      # is deliberately dead code - REMOVED_MODULE_TOMBSTONES fires on the
      # as-written name before this alias is consumed.
      "openssl_certificate"                   => "community.crypto.x509_certificate",
      "ansible.builtin.openssl_certificate"   => "community.crypto.x509_certificate",
      "ansible.legacy.openssl_certificate"    => "community.crypto.x509_certificate",
      "community.crypto.openssl_certificate"  => "community.crypto.x509_certificate",
      "community.general.openssl_certificate" => "community.crypto.x509_certificate",
      # openssl_certificate_info is x509_certificate_info's old name, the
      # same rename story and five spellings as above.
      "openssl_certificate_info"                   => "community.crypto.x509_certificate_info",
      "ansible.builtin.openssl_certificate_info"   => "community.crypto.x509_certificate_info",
      "ansible.legacy.openssl_certificate_info"    => "community.crypto.x509_certificate_info",
      "community.crypto.openssl_certificate_info"  => "community.crypto.x509_certificate_info",
      "community.general.openssl_certificate_info" => "community.crypto.x509_certificate_info",
      # snap, zypper and make have no entries here: their redirects live in
      # ansible-core's builtin runtime (ansible_builtin_runtime.yml), which
      # PlaybookParser follows as a table (resolve_module_name /
      # builtin_runtime_redirect_target - see issue #2341).
      #
      # community.general's pre-2.0 docker_* FQCNs still need explicit pairs:
      # that redirect lives in the collection's meta/runtime.yml, which the
      # baked collection table carries no redirect for (see
      # REMOVED_MODULE_TOMBSTONES). The bare spellings need no entries -
      # ansible-core's builtin runtime redirects docker_container onto
      # community.docker.
      "community.general.docker_container"    => "community.docker.docker_container",
      "community.general.docker_image"        => "community.docker.docker_image",
      "community.general.docker_network"      => "community.docker.docker_network",
      "community.general.docker_network_info" => "community.docker.docker_network_info",
      # virt_net's collection namespace (see its AVAILABLE_PLUGINS entry).
      "community.libvirt.virt_net"  => "virt_net",
      "community.libvirt.virt_pool" => "virt_pool",
      # json_file (issue #1835) is krikri's own extension, so
      # krikri.json_file is its only FQCN; ansible.builtin.json_file is
      # deliberately NOT aliased (no such Ansible module exists).
      "krikri.json_file" => "json_file",
      # github_release_install (issue #3790) is krikri's own extension, so
      # krikri.github_release_install is its only FQCN;
      # ansible.builtin.github_release_install is deliberately NOT aliased
      # (no such Ansible module exists, and pretending otherwise would
      # hide the playbook's real ansible-playbook failure).
      "krikri.github_release_install" => "github_release_install",
    }

    # community.docker's own removal text for docker_compose v1 (EOL since
    # July 2022, removed in community.docker v4.0.0), verified live against
    # ansible-core 2.19.11. Shared verbatim by all three spellings: Ansible
    # echoes the RESOLVED module name, never the as-written spelling.
    DOCKER_COMPOSE_REMOVAL_MESSAGE = "The 'community.docker.docker_compose' module has been removed. " \
                                     "This module uses docker-compose v1, which is End of Life since July 2022. " \
                                     "Please migrate to community.docker.docker_compose_v2. " \
                                     "This feature was removed from collection 'community.docker' version 4.0.0."

    # Collection-level plugin deprecations that fire at task-load time,
    # keyed by module FQCN: each collection's meta/runtime.yml plugin_routing
    # deprecation entry (warning_text plus the collection and removal
    # version). Real resolves a task's module at load time and
    # record_deprecation warns once per distinct message per run; every task
    # result also carries the `deprecations` entry (TaskExecutor's
    # DeferredWarningContext). Bare spellings warn with the RESOLVED FQCN when
    # a builtin-runtime redirect or the task's `collections:` scope reaches
    # the collection (amazon.aws excepted - see redirect_deprecation_lookup's
    # explicit prefix).
    #
    # Only deprecations observable in krikri's own runs belong here, even
    # for unsupported modules: community.mysql's redirect to ansible.mysql.*
    # (removal_version 6.0.0, installed 5.0.2) includes mysql_replication and
    # mysql_role; community.general's proxmox_kvm moved to community.proxmox
    # (removal 15.0.0).
    REDIRECT_DEPRECATIONS = {
      "community.mysql.mysql_db"          => {warning_text: "Use ansible.mysql.mysql_db instead.", collection: "community.mysql", version: "6.0.0"},
      "community.mysql.mysql_info"        => {warning_text: "Use ansible.mysql.mysql_info instead.", collection: "community.mysql", version: "6.0.0"},
      "community.mysql.mysql_query"       => {warning_text: "Use ansible.mysql.mysql_query instead.", collection: "community.mysql", version: "6.0.0"},
      "community.mysql.mysql_replication" => {warning_text: "Use ansible.mysql.mysql_replication instead.", collection: "community.mysql", version: "6.0.0"},
      "community.mysql.mysql_role"        => {warning_text: "Use ansible.mysql.mysql_role instead.", collection: "community.mysql", version: "6.0.0"},
      "community.mysql.mysql_user"        => {warning_text: "Use ansible.mysql.mysql_user instead.", collection: "community.mysql", version: "6.0.0"},
      "community.mysql.mysql_variables"   => {warning_text: "Use ansible.mysql.mysql_variables instead.", collection: "community.mysql", version: "6.0.0"},
      "community.general.proxmox"         => {warning_text: "The proxmox content has been moved to community.proxmox.", collection: "community.general", version: "15.0.0"},
      "community.general.proxmox_kvm"     => {warning_text: "The proxmox content has been moved to community.proxmox.", collection: "community.general", version: "15.0.0"},
      # Windows-only module; the load-time warning still prints.
      "community.windows.win_audit_policy_system" => {warning_text: "win_audit_policy_system will be removed in a future release of this collection. Use ansible.windows.win_audit_policy_system instead.", collection: "community.windows", version: "4.0.0"},
      # amazon.aws's own rename deprecation (meta/runtime.yml, amazon.aws
      # 10.x); see redirect_deprecation_lookup for the bare-name prefix
      # (issue #865).
      "amazon.aws.ec2_vpc_peer" => {warning_text: "ec2_vpc_peer has been renamed to ec2_vpc_peering. Please update your tasks.", collection: "amazon.aws", version: "13.0.0"},
      # community.digitalocean's meta/runtime.yml deprecates digital_ocean
      # with no redirect (removal_version 2.0.0); only its load-time warning
      # is observable (issue #2253). Bare `digital_ocean:` reaches it through
      # ansible_builtin_runtime.yml - see redirect_deprecation_lookup.
      "community.digitalocean.digital_ocean" => {warning_text: "see plugin documentation for details", collection: "community.digitalocean", version: "2.0.0"},
      # community.postgresql 4.2.0 deprecates postgresql_set in favor of
      # postgresql_alter_system (removal 5.0.0; issue #3009).
      "community.postgresql.postgresql_set" => {warning_text: "Use postgresql_alter_system instead.", collection: "community.postgresql", version: "5.0.0"},
      # ansible-core's own builtin-runtime deprecations for apt_repository
      # and apt_key (removal_version "2.25"; live-verified vs 2.21.6). The
      # FQCN spelling echoes ansible.builtin.<name> while bare/ansible.legacy
      # spellings echo the bare name, so the table carries explicit FQCN and
      # bare entries.
      "ansible.builtin.apt_repository" => {warning_text: "Use deb822_repository instead.", collection: "ansible.builtin", version: "2.25"},
      "apt_repository"                 => {warning_text: "Use deb822_repository instead.", collection: "ansible.builtin", version: "2.25"},
      "apt_key"                        => {warning_text: "Use deb822_repository instead.", collection: "ansible.builtin", version: "2.25"},
      "ansible.builtin.apt_key"        => {warning_text: "Use deb822_repository instead.", collection: "ansible.builtin", version: "2.25"},
    }

    alias RedirectDeprecation = {String, NamedTuple(warning_text: String, collection: String, version: String)}

    # The table entry for a module name, together with the FQCN the warning
    # must carry: an as-written FQCN matches directly, a bare spelling is
    # qualified through a builtin-runtime redirect, the task's `collections:`
    # scope, or the explicit amazon.aws prefix. Real's loader only reaches a
    # collection from a bare name that way before record_deprecation fires;
    # a name it refuses outright (bare `mysql_role:`) warns not at all.
    private def self.redirect_deprecation_lookup(name : String, collections : Array(String)? = nil) : RedirectDeprecation?
      # The bare apt_key entry is keyed as-written (real echoes "apt_key"),
      # so it must win before the qualification below.
      if entry = REDIRECT_DEPRECATIONS[name]?
        return {name, entry}
      end
      if name.includes?(".")
        # ansible.legacy. resolves through the builtin-runtime's bare key, so
        # its console line echoes the BARE name (live-verified vs 2.21.6).
        if name.starts_with?("ansible.legacy.") && (bare = name.split(".").last?)
          if entry = REDIRECT_DEPRECATIONS[bare]?
            return {bare, entry}
          end
        end
        # Real chases the redirect chain from any dotted spelling
        # (ansible.builtin./ansible.legacy. included) and records the
        # deprecation at the hop whose routing entry carries it.
        return redirect_deprecation_at_hop(name)
      end
      redirect_deprecation_bare_lookup(name, collections)
    end

    private def self.redirect_deprecation_bare_lookup(name : String, collections : Array(String)?) : RedirectDeprecation?
      # Real's loader tries each scope entry as `{collection}.{name}` before
      # the last-ditch ansible.legacy builtin-runtime hop, and stops at the
      # first candidate that resolves. A scoped native module therefore
      # silences the redirect deprecation the builtin hop would have recorded
      # (ansible.mysql's mysql_db under collections: [ansible.mysql]).
      if collections
        collections.each do |collection|
          qualified = "#{collection}.#{name}"
          if entry = redirect_deprecation_at_hop(qualified)
            return entry
          end
          return nil if CollectionIndex.reference_resolves?(qualified)[:resolves] == true
        end
      end
      redirect_deprecation_first_hop_lookup(name) ||
        redirect_deprecation_at_hop(name) ||
        redirect_deprecation_aws_lookup(name)
    end

    # A bare name whose builtin-runtime hop lands on a deprecated collection
    # module warns with that hop's FQCN even when the target collection
    # redirects further (`mysql_info` -> community.mysql.mysql_info ->
    # ansible.mysql.mysql_info); real records the warning at the first hop.
    private def self.redirect_deprecation_first_hop_lookup(name : String) : RedirectDeprecation?
      target = CollectionIndex.builtin_module_redirect(name) ||
               CollectionIndex.builtin_action_redirect(name) || return nil
      if entry = REDIRECT_DEPRECATIONS[target]?
        return {target, entry}
      end
      nil
    end

    # Bare AWS names reach the table through this explicit prefix (issue #865).
    private def self.redirect_deprecation_aws_lookup(name : String) : RedirectDeprecation?
      qualified = "amazon.aws.#{name}"
      if entry = REDIRECT_DEPRECATIONS[qualified]?
        return {qualified, entry}
      end
      nil
    end

    private def self.redirect_deprecation_at_hop(name : String) : {String, NamedTuple(warning_text: String, collection: String, version: String)}?
      CollectionIndex.module_redirect_hops(name).each do |hop|
        if entry = REDIRECT_DEPRECATIONS[hop]?
          return {hop, entry}
        end
      end
      nil
    end

    # The FQCN the deprecation echoes on the console, nil for every other
    # name. Callers compare it against the as-written spelling to tell whether
    # real kept the YAML tag on the name (as-written FQCN -> positioned
    # Origin; bare/ansible.legacy -> position-less `Origin: <unknown>`,
    # issue #973).
    def self.redirect_deprecation_fqcn(name : String, collections : Array(String)? = nil) : String?
      if lookup = redirect_deprecation_lookup(name, collections)
        lookup[0]
      end
    end

    # The exact console [DEPRECATION WARNING] text ansible-core 2.19.11 prints
    # for one of the deprecations above: the loader's warning_text after the
    # "has been deprecated." stem, followed by Display's removal-version tail.
    # nil for every other name.
    def self.redirect_deprecation_text(name : String, collections : Array(String)? = nil) : String?
      fqcn, entry = redirect_deprecation_lookup(name, collections) || return nil
      # Display joins the loader's msg onto its removal tail through
      # join_sentences, terminating an unpunctuated msg with a period before
      # the tail. The result entry below keeps the loader's unpunctuated msg.
      message = "#{fqcn} has been deprecated. #{entry[:warning_text]}"
      message += "." unless message.ends_with?('.') || message.ends_with?('!') || message.ends_with?('?')
      if entry[:collection] == "ansible.builtin"
        "#{message} This feature will be removed from ansible-core version #{entry[:version]}."
      else
        "#{message} This feature will be removed from collection '#{entry[:collection]}' version #{entry[:version]}."
      end
    end

    # The `deprecations` result entry real attaches to every executed task
    # result for a deprecated module (live-verified: msg carries NO removal
    # tail; only the console line does). nil for every other name.
    def self.redirect_deprecation_result_entry(name : String, collections : Array(String)? = nil) : JSON::Any?
      fqcn, entry = redirect_deprecation_lookup(name, collections) || return nil
      JSON.parse({
        "msg"             => "#{fqcn} has been deprecated. #{entry[:warning_text]}",
        "collection_name" => entry[:collection],
        "version"         => entry[:version],
        "deprecator"      => {
          "resolved_name" => entry[:collection],
          "type"          => nil,
        },
      }.to_json)
    end

    # Whether a module's load-time deprecation warning carries an Origin
    # block: only the two builtin-core deprecations do (issues #917/#918,
    # #3221). Matched on the bare trailing segment because the table is keyed
    # by bare and FQCN spellings alike.
    def self.origin_carrying_builtin_deprecation?(name : String) : Bool
      case name.split(".").last?
      when "apt_key", "apt_repository" then true
      else                                  false
      end
    end

    # ansible-core's own builtin-runtime tombstones for the three
    # pre-collection F5 module names - the exact console [ERROR] text
    # ansible-playbook 2.19.11 prints (every spelling's message names the
    # ansible.builtin FQCN).
    BIGIP_ASM_POLICY_REMOVAL_MESSAGE = "The 'ansible.builtin.bigip_asm_policy' module has been removed. " \
                                       "bigip_asm_policy has been removed please use bigip_asm_policy_manage instead. " \
                                       "This feature was removed from ansible-core in a release after 2019-11-06."
    BIGIP_FACTS_REMOVAL_MESSAGE = "The 'ansible.builtin.bigip_facts' module has been removed. " \
                                  "bigip_facts has been removed please use bigip_device_info module. " \
                                  "This feature was removed from ansible-core in a release after 2019-11-06."
    BIGIP_GTM_FACTS_REMOVAL_MESSAGE = "The 'ansible.builtin.bigip_gtm_facts' module has been removed. " \
                                      "bigip_gtm_facts has been removed please use bigip_device_info module. " \
                                      "This feature was removed from ansible-core in a release after 2019-11-06."

    # Bare module names ansible-core can no longer resolve in ANY collection
    # (removed from ansible-core years ago and from the collections that
    # absorbed them). Deliberately minimal: an entry here hard-stops the whole
    # run at parse time, so a name belongs here only when it is unresolvable
    # on EVERY real controller. Value is Ansible's own hard-stop error text:
    # nil means the generic couldn't-resolve wording; a string means Ansible
    # prints its own removal message (verified live vs 2.19.11).
    REMOVED_MODULE_TOMBSTONES = {
      "ec2_remote_facts"                 => nil,
      "ansible.builtin.ec2_remote_facts" => nil,
      "ansible.legacy.ec2_remote_facts"  => nil,
      "amazon.aws.ec2_remote_facts"      => nil,
      # ec2_ami_find was removed from ansible-core in 2.9 and never migrated
      # into amazon.aws/community.aws; every current controller refuses the
      # whole playbook at load with the generic couldn't-resolve wording, rc=4
      # (issue #1665).
      "ec2_ami_find"                 => nil,
      "ansible.builtin.ec2_ami_find" => nil,
      "ansible.legacy.ec2_ami_find"  => nil,
      # ec2_vpc was dropped rather than migrated (amazon.aws shipped the split
      # ec2_vpc_net/ec2_vpc_subnet modules instead); no current collection or
      # builtin-runtime entry names it, so all five spellings refuse at load
      # with the generic couldn't-resolve wording, rc=4, naming the AS-WRITTEN
      # spelling (probed real 2.21.6; issue #1842).
      "ec2_vpc"                 => nil,
      "ansible.builtin.ec2_vpc" => nil,
      "ansible.legacy.ec2_vpc"  => nil,
      "amazon.aws.ec2_vpc"      => nil,
      "community.aws.ec2_vpc"   => nil,
      # community.aws deprecated ec2_elb_facts in 2.0.0 (removal 3.0.0) and
      # ships no module or routing entry since, while ansible_builtin_runtime
      # still redirects the bare name there - all spellings refuse at load with
      # the generic couldn't-resolve wording, rc=4, naming the AS-WRITTEN
      # spelling (probed real 2.21.6; issue #1592).
      "ec2_elb_facts"                 => nil,
      "ansible.builtin.ec2_elb_facts" => nil,
      "ansible.legacy.ec2_elb_facts"  => nil,
      "community.aws.ec2_elb_facts"   => nil,
      # facts was setup's alias through ansible-core 2.20; 2.21 removed it
      # with no redirect, so every 2.21.6 controller refuses the whole
      # playbook at load with the generic couldn't-resolve wording, rc=4
      # (probed live: message names the AS-WRITTEN spelling). The
      # AVAILABLE_PLUGINS entry and plugins/facts.cr stay for the engine's own
      # gather path; tombstoning the NAME is what refuses a `facts:` task at
      # parse time (issue #3116).
      "facts"                 => nil,
      "ansible.builtin.facts" => nil,
      "ansible.legacy.facts"  => nil,
      # Removed from community.general in v10.0.0; the FQCN gets its own
      # tombstone message from the collection reference data below, the bare
      # spelling stays on the generic-refusal nil entry.
      "consul_acl" => nil,
      # Removed from community.general in v2.0.0 (superseded by
      # docker_compose). Bare `docker_service:` resolves through
      # ansible_builtin_runtime.yml onto community.general.docker_service and
      # hits that collection's tombstone (rc=1, NOT the generic rc=4) - the
      # nil entry here is the fallback for controllers WITHOUT
      # community.general installed; with it, raise_unresolvable_module_error's
      # redirect-target hop supplies the FQCN message from the collection data
      # below (live-verified vs 2.19.11; issue #8).
      "docker_service" => nil,
      # ansible-core's own builtin-runtime module tombstones (three
      # pre-collection F5 names, removal_date 2019-11-06): refuse on EVERY
      # controller unconditionally with rc=1 and the message built from the
      # loader's "The '<fqcn>' module has been removed." wrapper plus the
      # table's warning_text plus the removal-date tail (live-verified vs
      # 2.19.11, all three spellings). f5_utils is plugin_routing.module_utils,
      # not a module tombstone, so bare `f5_utils:` stays on the generic rc=4.
      "bigip_asm_policy"                 => BIGIP_ASM_POLICY_REMOVAL_MESSAGE,
      "ansible.builtin.bigip_asm_policy" => BIGIP_ASM_POLICY_REMOVAL_MESSAGE,
      "ansible.legacy.bigip_asm_policy"  => BIGIP_ASM_POLICY_REMOVAL_MESSAGE,
      "bigip_facts"                      => BIGIP_FACTS_REMOVAL_MESSAGE,
      "ansible.builtin.bigip_facts"      => BIGIP_FACTS_REMOVAL_MESSAGE,
      "ansible.legacy.bigip_facts"       => BIGIP_FACTS_REMOVAL_MESSAGE,
      "bigip_gtm_facts"                  => BIGIP_GTM_FACTS_REMOVAL_MESSAGE,
      "ansible.builtin.bigip_gtm_facts"  => BIGIP_GTM_FACTS_REMOVAL_MESSAGE,
      "ansible.legacy.bigip_gtm_facts"   => BIGIP_GTM_FACTS_REMOVAL_MESSAGE,
      # docker_compose (the compose v1 module) - community.docker removed it
      # in v4.0.0, and community.general's redirect lands on that tombstone.
      # Message is the collection's own removal text naming the RESOLVED
      # community.docker.docker_compose spelling for all three spellings
      # (verified live vs 2.19.11). The v1 module is tombstoned only;
      # docker_compose_v2 is a separate implemented plugin
      # (plugins/docker_compose_v2.cr).
      "community.docker.docker_compose"  => DOCKER_COMPOSE_REMOVAL_MESSAGE,
      "community.general.docker_compose" => DOCKER_COMPOSE_REMOVAL_MESSAGE,
      "docker_compose"                   => DOCKER_COMPOSE_REMOVAL_MESSAGE,
      # Tombstoned-removed module FQCNs and their load-time refusal text, from
      # each collection's meta/runtime.yml plugin_routing tombstone (probed
      # against ansible-core 2.19.11, stored in .tombstones_ref.json). Real
      # refuses the WHOLE playbook at load: rc=1, zero tasks run, even behind
      # `when: false`, with "[ERROR]: <msg>" plus Origin on stderr. All 160
      # entries are type "modules"; ansible.builtin.include's action tombstone
      # is refused upstream (see RemovedActionError). Bare/ansible.builtin./
      # ansible.legacy. spellings are NOT added here: the check also consults
      # the RESOLVED name (see raise_unresolvable_module_error's resolved:
      # parameter).
      "ansible.windows.win_domain"                                 => "The 'ansible.windows.win_domain' module has been removed. Use microsoft.ad.domain instead. This feature was removed from collection 'ansible.windows' version 3.0.0.",
      "ansible.windows.win_domain_controller"                      => "The 'ansible.windows.win_domain_controller' module has been removed. Use microsoft.ad.domain_controller instead. This feature was removed from collection 'ansible.windows' version 3.0.0.",
      "ansible.windows.win_domain_membership"                      => "The 'ansible.windows.win_domain_membership' module has been removed. Use microsoft.ad.membership instead. This feature was removed from collection 'ansible.windows' version 3.0.0.",
      "community.crypto.acme_account_facts"                        => "The 'community.crypto.acme_account_facts' module has been removed. The 'community.crypto.acme_account_facts' module has been renamed to 'community.crypto.acme_account_info'. This feature was removed from collection 'community.crypto' version 2.0.0.",
      "community.crypto.ecs_certificate"                           => "The 'community.crypto.ecs_certificate' module has been removed. The 'community.crypto.ecs_certificate' module has been removed due to the upcoming sunsetting of the ECS service. Please use community.crypto 2.x.y to continue using this module. This feature was removed from collection 'community.crypto' version 3.0.0.",
      "community.crypto.ecs_domain"                                => "The 'community.crypto.ecs_domain' module has been removed. The 'community.crypto.ecs_domain' module has been removed due to the upcoming sunsetting of the ECS service. Please use community.crypto 2.x.y to continue using this module. This feature was removed from collection 'community.crypto' version 3.0.0.",
      "community.crypto.openssl_certificate"                       => "The 'community.crypto.openssl_certificate' module has been removed. The 'community.crypto.openssl_certificate' module has been renamed to 'community.crypto.x509_certificate'. This feature was removed from collection 'community.crypto' version 2.0.0.",
      "community.crypto.openssl_certificate_info"                  => "The 'community.crypto.openssl_certificate_info' module has been removed. The 'community.crypto.openssl_certificate_info' module has been renamed to 'community.crypto.x509_certificate_info'. This feature was removed from collection 'community.crypto' version 2.0.0.",
      "community.general.ali_instance_facts"                       => "The 'community.general.ali_instance_facts' module has been removed. Use community.general.ali_instance_info instead. This feature was removed from collection 'community.general' version 3.0.0.",
      "community.general.bearychat"                                => "The 'community.general.bearychat' module has been removed. Chat service is no longer available. This feature was removed from collection 'community.general' version 12.0.0.",
      "community.general.clc_alert_policy"                         => "The 'community.general.clc_alert_policy' module has been removed. CenturyLink Cloud services went EOL in September 2023. This feature was removed from collection 'community.general' version 11.0.0.",
      "community.general.clc_blueprint_package"                    => "The 'community.general.clc_blueprint_package' module has been removed. CenturyLink Cloud services went EOL in September 2023. This feature was removed from collection 'community.general' version 11.0.0.",
      "community.general.clc_firewall_policy"                      => "The 'community.general.clc_firewall_policy' module has been removed. CenturyLink Cloud services went EOL in September 2023. This feature was removed from collection 'community.general' version 11.0.0.",
      "community.general.clc_group"                                => "The 'community.general.clc_group' module has been removed. CenturyLink Cloud services went EOL in September 2023. This feature was removed from collection 'community.general' version 11.0.0.",
      "community.general.clc_loadbalancer"                         => "The 'community.general.clc_loadbalancer' module has been removed. CenturyLink Cloud services went EOL in September 2023. This feature was removed from collection 'community.general' version 11.0.0.",
      "community.general.clc_modify_server"                        => "The 'community.general.clc_modify_server' module has been removed. CenturyLink Cloud services went EOL in September 2023. This feature was removed from collection 'community.general' version 11.0.0.",
      "community.general.clc_publicip"                             => "The 'community.general.clc_publicip' module has been removed. CenturyLink Cloud services went EOL in September 2023. This feature was removed from collection 'community.general' version 11.0.0.",
      "community.general.clc_server"                               => "The 'community.general.clc_server' module has been removed. CenturyLink Cloud services went EOL in September 2023. This feature was removed from collection 'community.general' version 11.0.0.",
      "community.general.clc_server_snapshot"                      => "The 'community.general.clc_server_snapshot' module has been removed. CenturyLink Cloud services went EOL in September 2023. This feature was removed from collection 'community.general' version 11.0.0.",
      "community.general.consul_acl"                               => "The 'community.general.consul_acl' module has been removed. Use community.general.consul_token and/or community.general.consul_policy instead. This feature was removed from collection 'community.general' version 10.0.0.",
      "community.general.docker_image_facts"                       => "The 'community.general.docker_image_facts' module has been removed. Use community.docker.docker_image_info instead. This feature was removed from collection 'community.general' version 2.0.0.",
      "community.general.docker_service"                           => "The 'community.general.docker_service' module has been removed. Use community.docker.docker_compose instead. This feature was removed from collection 'community.general' version 2.0.0.",
      "community.general.facter"                                   => "The 'community.general.facter' module has been removed. Use community.general.facter_facts instead. This feature was removed from collection 'community.general' version 12.0.0.",
      "community.general.flowdock"                                 => "The 'community.general.flowdock' module has been removed. This module relied on HTTPS APIs that do not exist anymore and there is no clear path to update. This feature was removed from collection 'community.general' version 9.0.0.",
      "community.general.foreman"                                  => "The 'community.general.foreman' module has been removed. Use the modules from the theforeman.foreman collection instead. This feature was removed from collection 'community.general' version 2.0.0.",
      "community.general.gcdns_record"                             => "The 'community.general.gcdns_record' module has been removed. Use google.cloud.gcp_dns_resource_record_set instead. This feature was removed from collection 'community.general' version 2.0.0.",
      "community.general.gcdns_zone"                               => "The 'community.general.gcdns_zone' module has been removed. Use google.cloud.gcp_dns_managed_zone instead. This feature was removed from collection 'community.general' version 2.0.0.",
      "community.general.gce"                                      => "The 'community.general.gce' module has been removed. Use google.cloud.gcp_compute_instance instead. This feature was removed from collection 'community.general' version 2.0.0.",
      "community.general.gcp_backend_service"                      => "The 'community.general.gcp_backend_service' module has been removed. Use google.cloud.gcp_compute_backend_service instead. This feature was removed from collection 'community.general' version 2.0.0.",
      "community.general.gcp_forwarding_rule"                      => "The 'community.general.gcp_forwarding_rule' module has been removed. Use google.cloud.gcp_compute_forwarding_rule or google.cloud.gcp_compute_global_forwarding_rule instead. This feature was removed from collection 'community.general' version 2.0.0.",
      "community.general.gcp_healthcheck"                          => "The 'community.general.gcp_healthcheck' module has been removed. Use google.cloud.gcp_compute_health_check, google.cloud.gcp_compute_http_health_check or google.cloud.gcp_compute_https_health_check instead. This feature was removed from collection 'community.general' version 2.0.0.",
      "community.general.gcp_target_proxy"                         => "The 'community.general.gcp_target_proxy' module has been removed. Use google.cloud.gcp_compute_target_http_proxy instead. This feature was removed from collection 'community.general' version 2.0.0.",
      "community.general.gcp_url_map"                              => "The 'community.general.gcp_url_map' module has been removed. Use google.cloud.gcp_compute_url_map instead. This feature was removed from collection 'community.general' version 2.0.0.",
      "community.general.gcpubsub_facts"                           => "The 'community.general.gcpubsub_facts' module has been removed. Use community.google.gcpubsub_info instead. This feature was removed from collection 'community.general' version 3.0.0.",
      "community.general.gcspanner"                                => "The 'community.general.gcspanner' module has been removed. Use google.cloud.gcp_spanner_database and/or google.cloud.gcp_spanner_instance instead. This feature was removed from collection 'community.general' version 2.0.0.",
      "community.general.github_hooks"                             => "The 'community.general.github_hooks' module has been removed. Use community.general.github_webhook and community.general.github_webhook_info instead. This feature was removed from collection 'community.general' version 2.0.0.",
      "community.general.hipchat"                                  => "The 'community.general.hipchat' module has been removed. The hipchat service has been discontinued and the self-hosted variant has been End of Life since 2020. This feature was removed from collection 'community.general' version 11.0.0.",
      "community.general.hpilo_facts"                              => "The 'community.general.hpilo_facts' module has been removed. Use community.general.hpilo_info instead. This feature was removed from collection 'community.general' version 3.0.0.",
      "community.general.idrac_redfish_facts"                      => "The 'community.general.idrac_redfish_facts' module has been removed. Use community.general.idrac_redfish_info instead. This feature was removed from collection 'community.general' version 3.0.0.",
      "community.general.jenkins_job_facts"                        => "The 'community.general.jenkins_job_facts' module has been removed. Use community.general.jenkins_job_info instead. This feature was removed from collection 'community.general' version 3.0.0.",
      "community.general.katello"                                  => "The 'community.general.katello' module has been removed. Use the modules from the theforeman.foreman collection instead. This feature was removed from collection 'community.general' version 2.0.0.",
      "community.general.ldap_attr"                                => "The 'community.general.ldap_attr' module has been removed. Use community.general.ldap_attrs instead. This feature was removed from collection 'community.general' version 3.0.0.",
      "community.general.logicmonitor"                             => "The 'community.general.logicmonitor' module has been removed. The logicmonitor_facts module is no longer maintained and the API used has been disabled in 2017. This feature was removed from collection 'community.general' version 1.0.0.",
      "community.general.logicmonitor_facts"                       => "The 'community.general.logicmonitor_facts' module has been removed. The logicmonitor_facts module is no longer maintained and the API used has been disabled in 2017. This feature was removed from collection 'community.general' version 1.0.0.",
      "community.general.memset_memstore_facts"                    => "The 'community.general.memset_memstore_facts' module has been removed. Use community.general.memset_memstore_info instead. This feature was removed from collection 'community.general' version 3.0.0.",
      "community.general.memset_server_facts"                      => "The 'community.general.memset_server_facts' module has been removed. Use community.general.memset_server_info instead. This feature was removed from collection 'community.general' version 3.0.0.",
      "community.general.na_cdot_aggregate"                        => "The 'community.general.na_cdot_aggregate' module has been removed. Use netapp.ontap.na_ontap_aggregate instead. This feature was removed from collection 'community.general' version 2.0.0.",
      "community.general.na_cdot_license"                          => "The 'community.general.na_cdot_license' module has been removed. Use netapp.ontap.na_ontap_license instead. This feature was removed from collection 'community.general' version 2.0.0.",
      "community.general.na_cdot_lun"                              => "The 'community.general.na_cdot_lun' module has been removed. Use netapp.ontap.na_ontap_lun instead. This feature was removed from collection 'community.general' version 2.0.0.",
      "community.general.na_cdot_qtree"                            => "The 'community.general.na_cdot_qtree' module has been removed. Use netapp.ontap.na_ontap_qtree instead. This feature was removed from collection 'community.general' version 2.0.0.",
      "community.general.na_cdot_svm"                              => "The 'community.general.na_cdot_svm' module has been removed. Use netapp.ontap.na_ontap_svm instead. This feature was removed from collection 'community.general' version 2.0.0.",
      "community.general.na_cdot_user"                             => "The 'community.general.na_cdot_user' module has been removed. Use netapp.ontap.na_ontap_user instead. This feature was removed from collection 'community.general' version 2.0.0.",
      "community.general.na_cdot_user_role"                        => "The 'community.general.na_cdot_user_role' module has been removed. Use netapp.ontap.na_ontap_user_role instead. This feature was removed from collection 'community.general' version 2.0.0.",
      "community.general.na_cdot_volume"                           => "The 'community.general.na_cdot_volume' module has been removed. Use netapp.ontap.na_ontap_volume instead. This feature was removed from collection 'community.general' version 2.0.0.",
      "community.general.na_ontap_gather_facts"                    => "The 'community.general.na_ontap_gather_facts' module has been removed. Use netapp.ontap.na_ontap_info instead. This feature was removed from collection 'community.general' version 3.0.0.",
      "community.general.nginx_status_facts"                       => "The 'community.general.nginx_status_facts' module has been removed. Use community.general.nginx_status_info instead. This feature was removed from collection 'community.general' version 3.0.0.",
      "community.general.one_image_facts"                          => "The 'community.general.one_image_facts' module has been removed. Use community.general.one_image_info instead. This feature was removed from collection 'community.general' version 3.0.0.",
      "community.general.onepassword_facts"                        => "The 'community.general.onepassword_facts' module has been removed. Use community.general.onepassword_info instead. This feature was removed from collection 'community.general' version 3.0.0.",
      "community.general.oneview_datacenter_facts"                 => "The 'community.general.oneview_datacenter_facts' module has been removed. Use community.general.oneview_datacenter_info instead. This feature was removed from collection 'community.general' version 3.0.0.",
      "community.general.oneview_enclosure_facts"                  => "The 'community.general.oneview_enclosure_facts' module has been removed. Use community.general.oneview_enclosure_info instead. This feature was removed from collection 'community.general' version 3.0.0.",
      "community.general.oneview_ethernet_network_facts"           => "The 'community.general.oneview_ethernet_network_facts' module has been removed. Use community.general.oneview_ethernet_network_info instead. This feature was removed from collection 'community.general' version 3.0.0.",
      "community.general.oneview_fc_network_facts"                 => "The 'community.general.oneview_fc_network_facts' module has been removed. Use community.general.oneview_fc_network_info instead. This feature was removed from collection 'community.general' version 3.0.0.",
      "community.general.oneview_fcoe_network_facts"               => "The 'community.general.oneview_fcoe_network_facts' module has been removed. Use community.general.oneview_fcoe_network_info instead. This feature was removed from collection 'community.general' version 3.0.0.",
      "community.general.oneview_logical_interconnect_group_facts" => "The 'community.general.oneview_logical_interconnect_group_facts' module has been removed. Use community.general.oneview_logical_interconnect_group_info instead. This feature was removed from collection 'community.general' version 3.0.0.",
      "community.general.oneview_network_set_facts"                => "The 'community.general.oneview_network_set_facts' module has been removed. Use community.general.oneview_network_set_info instead. This feature was removed from collection 'community.general' version 3.0.0.",
      "community.general.oneview_san_manager_facts"                => "The 'community.general.oneview_san_manager_facts' module has been removed. Use community.general.oneview_san_manager_info instead. This feature was removed from collection 'community.general' version 3.0.0.",
      "community.general.online_server_facts"                      => "The 'community.general.online_server_facts' module has been removed. Use community.general.online_server_info instead. This feature was removed from collection 'community.general' version 3.0.0.",
      "community.general.online_user_facts"                        => "The 'community.general.online_user_facts' module has been removed. Use community.general.online_user_info instead. This feature was removed from collection 'community.general' version 3.0.0.",
      "community.general.ovirt"                                    => "The 'community.general.ovirt' module has been removed. Use ovirt.ovirt.ovirt_vm instead. This feature was removed from collection 'community.general' version 3.0.0.",
      "community.general.ovirt_affinity_label_facts"               => "The 'community.general.ovirt_affinity_label_facts' module has been removed. Use ovirt.ovirt.ovirt_affinity_label_info instead. This feature was removed from collection 'community.general' version 3.0.0.",
      "community.general.ovirt_api_facts"                          => "The 'community.general.ovirt_api_facts' module has been removed. Use ovirt.ovirt.ovirt_api_info instead. This feature was removed from collection 'community.general' version 3.0.0.",
      "community.general.ovirt_cluster_facts"                      => "The 'community.general.ovirt_cluster_facts' module has been removed. Use ovirt.ovirt.ovirt_cluster_info instead. This feature was removed from collection 'community.general' version 3.0.0.",
      "community.general.ovirt_datacenter_facts"                   => "The 'community.general.ovirt_datacenter_facts' module has been removed. Use ovirt.ovirt.ovirt_datacenter_info instead. This feature was removed from collection 'community.general' version 3.0.0.",
      "community.general.ovirt_disk_facts"                         => "The 'community.general.ovirt_disk_facts' module has been removed. Use ovirt.ovirt.ovirt_disk_info instead. This feature was removed from collection 'community.general' version 3.0.0.",
      "community.general.ovirt_event_facts"                        => "The 'community.general.ovirt_event_facts' module has been removed. Use ovirt.ovirt.ovirt_event_info instead. This feature was removed from collection 'community.general' version 3.0.0.",
      "community.general.ovirt_external_provider_facts"            => "The 'community.general.ovirt_external_provider_facts' module has been removed. Use ovirt.ovirt.ovirt_external_provider_info instead. This feature was removed from collection 'community.general' version 3.0.0.",
      "community.general.ovirt_group_facts"                        => "The 'community.general.ovirt_group_facts' module has been removed. Use ovirt.ovirt.ovirt_group_info instead. This feature was removed from collection 'community.general' version 3.0.0.",
      "community.general.ovirt_host_facts"                         => "The 'community.general.ovirt_host_facts' module has been removed. Use ovirt.ovirt.ovirt_host_info instead. This feature was removed from collection 'community.general' version 3.0.0.",
      "community.general.ovirt_host_storage_facts"                 => "The 'community.general.ovirt_host_storage_facts' module has been removed. Use ovirt.ovirt.ovirt_host_storage_info instead. This feature was removed from collection 'community.general' version 3.0.0.",
      "community.general.ovirt_network_facts"                      => "The 'community.general.ovirt_network_facts' module has been removed. Use ovirt.ovirt.ovirt_network_info instead. This feature was removed from collection 'community.general' version 3.0.0.",
      "community.general.ovirt_nic_facts"                          => "The 'community.general.ovirt_nic_facts' module has been removed. Use ovirt.ovirt.ovirt_nic_info instead. This feature was removed from collection 'community.general' version 3.0.0.",
      "community.general.ovirt_permission_facts"                   => "The 'community.general.ovirt_permission_facts' module has been removed. Use ovirt.ovirt.ovirt_permission_info instead. This feature was removed from collection 'community.general' version 3.0.0.",
      "community.general.ovirt_quota_facts"                        => "The 'community.general.ovirt_quota_facts' module has been removed. Use ovirt.ovirt.ovirt_quota_info instead. This feature was removed from collection 'community.general' version 3.0.0.",
      "community.general.ovirt_scheduling_policy_facts"            => "The 'community.general.ovirt_scheduling_policy_facts' module has been removed. Use ovirt.ovirt.ovirt_scheduling_policy_info instead. This feature was removed from collection 'community.general' version 3.0.0.",
      "community.general.ovirt_snapshot_facts"                     => "The 'community.general.ovirt_snapshot_facts' module has been removed. Use ovirt.ovirt.ovirt_snapshot_info instead. This feature was removed from collection 'community.general' version 3.0.0.",
      "community.general.ovirt_storage_domain_facts"               => "The 'community.general.ovirt_storage_domain_facts' module has been removed. Use ovirt.ovirt.ovirt_storage_domain_info instead. This feature was removed from collection 'community.general' version 3.0.0.",
      "community.general.ovirt_storage_template_facts"             => "The 'community.general.ovirt_storage_template_facts' module has been removed. Use ovirt.ovirt.ovirt_storage_template_info instead. This feature was removed from collection 'community.general' version 3.0.0.",
      "community.general.ovirt_storage_vm_facts"                   => "The 'community.general.ovirt_storage_vm_facts' module has been removed. Use ovirt.ovirt.ovirt_storage_vm_info instead. This feature was removed from collection 'community.general' version 3.0.0.",
      "community.general.ovirt_tag_facts"                          => "The 'community.general.ovirt_tag_facts' module has been removed. Use ovirt.ovirt.ovirt_tag_info instead. This feature was removed from collection 'community.general' version 3.0.0.",
      "community.general.ovirt_template_facts"                     => "The 'community.general.ovirt_template_facts' module has been removed. Use ovirt.ovirt.ovirt_template_info instead. This feature was removed from collection 'community.general' version 3.0.0.",
      "community.general.ovirt_user_facts"                         => "The 'community.general.ovirt_user_facts' module has been removed. Use ovirt.ovirt.ovirt_user_info instead. This feature was removed from collection 'community.general' version 3.0.0.",
      "community.general.ovirt_vm_facts"                           => "The 'community.general.ovirt_vm_facts' module has been removed. Use ovirt.ovirt.ovirt_vm_info instead. This feature was removed from collection 'community.general' version 3.0.0.",
      "community.general.ovirt_vmpool_facts"                       => "The 'community.general.ovirt_vmpool_facts' module has been removed. Use ovirt.ovirt.ovirt_vmpool_info instead. This feature was removed from collection 'community.general' version 3.0.0.",
      "community.general.profitbricks"                             => "The 'community.general.profitbricks' module has been removed. Supporting library is unsupported since 2021. This feature was removed from collection 'community.general' version 11.0.0.",
      "community.general.profitbricks_datacenter"                  => "The 'community.general.profitbricks_datacenter' module has been removed. Supporting library is unsupported since 2021. This feature was removed from collection 'community.general' version 11.0.0.",
      "community.general.profitbricks_nic"                         => "The 'community.general.profitbricks_nic' module has been removed. Supporting library is unsupported since 2021. This feature was removed from collection 'community.general' version 11.0.0.",
      "community.general.profitbricks_volume"                      => "The 'community.general.profitbricks_volume' module has been removed. Supporting library is unsupported since 2021. This feature was removed from collection 'community.general' version 11.0.0.",
      "community.general.profitbricks_volume_attachments"          => "The 'community.general.profitbricks_volume_attachments' module has been removed. Supporting library is unsupported since 2021. This feature was removed from collection 'community.general' version 11.0.0.",
      "community.general.purefa_facts"                             => "The 'community.general.purefa_facts' module has been removed. Use purestorage.flasharray.purefa_info instead. This feature was removed from collection 'community.general' version 3.0.0.",
      "community.general.purefb_facts"                             => "The 'community.general.purefb_facts' module has been removed. Use purestorage.flashblade.purefb_info instead. This feature was removed from collection 'community.general' version 3.0.0.",
      "community.general.python_requirements_facts"                => "The 'community.general.python_requirements_facts' module has been removed. Use community.general.python_requirements_info instead. This feature was removed from collection 'community.general' version 3.0.0.",
      "community.general.rax"                                      => "The 'community.general.rax' module has been removed. This module relied on the deprecated package pyrax. This feature was removed from collection 'community.general' version 9.0.0.",
      "community.general.rax_cbs"                                  => "The 'community.general.rax_cbs' module has been removed. This module relied on the deprecated package pyrax. This feature was removed from collection 'community.general' version 9.0.0.",
      "community.general.rax_cbs_attachments"                      => "The 'community.general.rax_cbs_attachments' module has been removed. This module relied on the deprecated package pyrax. This feature was removed from collection 'community.general' version 9.0.0.",
      "community.general.rax_cdb"                                  => "The 'community.general.rax_cdb' module has been removed. This module relied on the deprecated package pyrax. This feature was removed from collection 'community.general' version 9.0.0.",
      "community.general.rax_cdb_database"                         => "The 'community.general.rax_cdb_database' module has been removed. This module relied on the deprecated package pyrax. This feature was removed from collection 'community.general' version 9.0.0.",
      "community.general.rax_cdb_user"                             => "The 'community.general.rax_cdb_user' module has been removed. This module relied on the deprecated package pyrax. This feature was removed from collection 'community.general' version 9.0.0.",
      "community.general.rax_clb"                                  => "The 'community.general.rax_clb' module has been removed. This module relied on the deprecated package pyrax. This feature was removed from collection 'community.general' version 9.0.0.",
      "community.general.rax_clb_nodes"                            => "The 'community.general.rax_clb_nodes' module has been removed. This module relied on the deprecated package pyrax. This feature was removed from collection 'community.general' version 9.0.0.",
      "community.general.rax_clb_ssl"                              => "The 'community.general.rax_clb_ssl' module has been removed. This module relied on the deprecated package pyrax. This feature was removed from collection 'community.general' version 9.0.0.",
      "community.general.rax_dns"                                  => "The 'community.general.rax_dns' module has been removed. This module relied on the deprecated package pyrax. This feature was removed from collection 'community.general' version 9.0.0.",
      "community.general.rax_dns_record"                           => "The 'community.general.rax_dns_record' module has been removed. This module relied on the deprecated package pyrax. This feature was removed from collection 'community.general' version 9.0.0.",
      "community.general.rax_facts"                                => "The 'community.general.rax_facts' module has been removed. This module relied on the deprecated package pyrax. This feature was removed from collection 'community.general' version 9.0.0.",
      "community.general.rax_files"                                => "The 'community.general.rax_files' module has been removed. This module relied on the deprecated package pyrax. This feature was removed from collection 'community.general' version 9.0.0.",
      "community.general.rax_files_objects"                        => "The 'community.general.rax_files_objects' module has been removed. This module relied on the deprecated package pyrax. This feature was removed from collection 'community.general' version 9.0.0.",
      "community.general.rax_identity"                             => "The 'community.general.rax_identity' module has been removed. This module relied on the deprecated package pyrax. This feature was removed from collection 'community.general' version 9.0.0.",
      "community.general.rax_keypair"                              => "The 'community.general.rax_keypair' module has been removed. This module relied on the deprecated package pyrax. This feature was removed from collection 'community.general' version 9.0.0.",
      "community.general.rax_meta"                                 => "The 'community.general.rax_meta' module has been removed. This module relied on the deprecated package pyrax. This feature was removed from collection 'community.general' version 9.0.0.",
      "community.general.rax_mon_alarm"                            => "The 'community.general.rax_mon_alarm' module has been removed. This module relied on the deprecated package pyrax. This feature was removed from collection 'community.general' version 9.0.0.",
      "community.general.rax_mon_check"                            => "The 'community.general.rax_mon_check' module has been removed. This module relied on the deprecated package pyrax. This feature was removed from collection 'community.general' version 9.0.0.",
      "community.general.rax_mon_entity"                           => "The 'community.general.rax_mon_entity' module has been removed. This module relied on the deprecated package pyrax. This feature was removed from collection 'community.general' version 9.0.0.",
      "community.general.rax_mon_notification"                     => "The 'community.general.rax_mon_notification' module has been removed. This module relied on the deprecated package pyrax. This feature was removed from collection 'community.general' version 9.0.0.",
      "community.general.rax_mon_notification_plan"                => "The 'community.general.rax_mon_notification_plan' module has been removed. This module relied on the deprecated package pyrax. This feature was removed from collection 'community.general' version 9.0.0.",
      "community.general.rax_network"                              => "The 'community.general.rax_network' module has been removed. This module relied on the deprecated package pyrax. This feature was removed from collection 'community.general' version 9.0.0.",
      "community.general.rax_queue"                                => "The 'community.general.rax_queue' module has been removed. This module relied on the deprecated package pyrax. This feature was removed from collection 'community.general' version 9.0.0.",
      "community.general.rax_scaling_group"                        => "The 'community.general.rax_scaling_group' module has been removed. This module relied on the deprecated package pyrax. This feature was removed from collection 'community.general' version 9.0.0.",
      "community.general.rax_scaling_policy"                       => "The 'community.general.rax_scaling_policy' module has been removed. This module relied on the deprecated package pyrax. This feature was removed from collection 'community.general' version 9.0.0.",
      "community.general.redfish_facts"                            => "The 'community.general.redfish_facts' module has been removed. Use community.general.redfish_info instead. This feature was removed from collection 'community.general' version 3.0.0.",
      "community.general.rhn_channel"                              => "The 'community.general.rhn_channel' module has been removed. RHN is EOL. This feature was removed from collection 'community.general' version 10.0.0.",
      "community.general.rhn_register"                             => "The 'community.general.rhn_register' module has been removed. RHN is EOL. This feature was removed from collection 'community.general' version 10.0.0.",
      "community.general.scaleway_image_facts"                     => "The 'community.general.scaleway_image_facts' module has been removed. Use community.general.scaleway_image_info instead. This feature was removed from collection 'community.general' version 3.0.0.",
      "community.general.scaleway_ip_facts"                        => "The 'community.general.scaleway_ip_facts' module has been removed. Use community.general.scaleway_ip_info instead. This feature was removed from collection 'community.general' version 3.0.0.",
      "community.general.scaleway_organization_facts"              => "The 'community.general.scaleway_organization_facts' module has been removed. Use community.general.scaleway_organization_info instead. This feature was removed from collection 'community.general' version 3.0.0.",
      "community.general.scaleway_security_group_facts"            => "The 'community.general.scaleway_security_group_facts' module has been removed. Use community.general.scaleway_security_group_info instead. This feature was removed from collection 'community.general' version 3.0.0.",
      "community.general.scaleway_server_facts"                    => "The 'community.general.scaleway_server_facts' module has been removed. Use community.general.scaleway_server_info instead. This feature was removed from collection 'community.general' version 3.0.0.",
      "community.general.scaleway_snapshot_facts"                  => "The 'community.general.scaleway_snapshot_facts' module has been removed. Use community.general.scaleway_snapshot_info instead. This feature was removed from collection 'community.general' version 3.0.0.",
      "community.general.scaleway_volume_facts"                    => "The 'community.general.scaleway_volume_facts' module has been removed. Use community.general.scaleway_volume_info instead. This feature was removed from collection 'community.general' version 3.0.0.",
      "community.general.sf_account_manager"                       => "The 'community.general.sf_account_manager' module has been removed. Use netapp.elementsw.na_elementsw_account instead. This feature was removed from collection 'community.general' version 2.0.0.",
      "community.general.sf_check_connections"                     => "The 'community.general.sf_check_connections' module has been removed. Use netapp.elementsw.na_elementsw_check_connections instead. This feature was removed from collection 'community.general' version 2.0.0.",
      "community.general.sf_snapshot_schedule_manager"             => "The 'community.general.sf_snapshot_schedule_manager' module has been removed. Use netapp.elementsw.na_elementsw_snapshot_schedule instead. This feature was removed from collection 'community.general' version 2.0.0.",
      "community.general.sf_volume_access_group_manager"           => "The 'community.general.sf_volume_access_group_manager' module has been removed. Use netapp.elementsw.na_elementsw_access_group instead. This feature was removed from collection 'community.general' version 2.0.0.",
      "community.general.sf_volume_manager"                        => "The 'community.general.sf_volume_manager' module has been removed. Use netapp.elementsw.na_elementsw_volume instead. This feature was removed from collection 'community.general' version 2.0.0.",
      "community.general.smartos_image_facts"                      => "The 'community.general.smartos_image_facts' module has been removed. Use community.general.smartos_image_info instead. This feature was removed from collection 'community.general' version 3.0.0.",
      "community.general.stackdriver"                              => "The 'community.general.stackdriver' module has been removed. This module relied on HTTPS APIs that do not exist anymore, and any new development in the direction of providing an alternative should happen in the context of the google.cloud collection. This feature was removed from collection 'community.general' version 9.0.0.",
      "community.general.vertica_facts"                            => "The 'community.general.vertica_facts' module has been removed. Use community.general.vertica_info instead. This feature was removed from collection 'community.general' version 3.0.0.",
      "community.general.webfaction_app"                           => "The 'community.general.webfaction_app' module has been removed. This module relied on HTTPS APIs that do not exist anymore and there is no clear path to update. This feature was removed from collection 'community.general' version 9.0.0.",
      "community.general.webfaction_db"                            => "The 'community.general.webfaction_db' module has been removed. This module relied on HTTPS APIs that do not exist anymore and there is no clear path to update. This feature was removed from collection 'community.general' version 9.0.0.",
      "community.general.webfaction_domain"                        => "The 'community.general.webfaction_domain' module has been removed. This module relied on HTTPS APIs that do not exist anymore and there is no clear path to update. This feature was removed from collection 'community.general' version 9.0.0.",
      "community.general.webfaction_mailbox"                       => "The 'community.general.webfaction_mailbox' module has been removed. This module relied on HTTPS APIs that do not exist anymore and there is no clear path to update. This feature was removed from collection 'community.general' version 9.0.0.",
      "community.general.webfaction_site"                          => "The 'community.general.webfaction_site' module has been removed. This module relied on HTTPS APIs that do not exist anymore and there is no clear path to update. This feature was removed from collection 'community.general' version 9.0.0.",
      "community.general.xenserver_guest_facts"                    => "The 'community.general.xenserver_guest_facts' module has been removed. Use community.general.xenserver_guest_info instead. This feature was removed from collection 'community.general' version 3.0.0.",
      "community.postgresql.postgresql_lang"                       => "The 'community.postgresql.postgresql_lang' module has been removed. Use community.postgresql.postgresql_ext instead. This feature was removed from collection 'community.postgresql' version 4.0.0.",
      "community.windows.win_domain_computer"                      => "The 'community.windows.win_domain_computer' module has been removed. Use microsoft.ad.computer instead. This feature was removed from collection 'community.windows' version 3.0.0.",
      "community.windows.win_domain_group"                         => "The 'community.windows.win_domain_group' module has been removed. Use microsoft.ad.group instead. This feature was removed from collection 'community.windows' version 3.0.0.",
      "community.windows.win_domain_group_membership"              => "The 'community.windows.win_domain_group_membership' module has been removed. Use microsoft.ad.group instead. This feature was removed from collection 'community.windows' version 3.0.0.",
      "community.windows.win_domain_object_info"                   => "The 'community.windows.win_domain_object_info' module has been removed. Use microsoft.ad.object_info instead. This feature was removed from collection 'community.windows' version 3.0.0.",
      "community.windows.win_domain_ou"                            => "The 'community.windows.win_domain_ou' module has been removed. Use microsoft.ad.ou instead. This feature was removed from collection 'community.windows' version 3.0.0.",
      "community.windows.win_domain_user"                          => "The 'community.windows.win_domain_user' module has been removed. Use microsoft.ad.user instead. This feature was removed from collection 'community.windows' version 3.0.0.",
      # kubernetes.core 2.0.0 tombstoned k8s_facts in favor of k8s_info;
      # bare `k8s_facts:` resolves through ansible_builtin_runtime.yml here
      # (issue #847). A controller without the collection falls back to the
      # generic rc=4, which the bare spelling's absence leaves untouched.
      "kubernetes.core.k8s_facts" => "The 'kubernetes.core.k8s_facts' module has been removed. Use kubernetes.core.k8s_info instead. This feature was removed from collection 'kubernetes.core' version 2.0.0.",
      # kubernetes.core 0.1.0 tombstoned k8s_raw (issue #2112); bare
      # `k8s_raw:` resolves through ansible_builtin_runtime.yml here.
      "kubernetes.core.k8s_raw" => "The 'kubernetes.core.k8s_raw' module has been removed. The k8s_raw module was slated for deprecation in Ansible 2.10 and has been removed. Use kubernetes.core.k8s instead. This feature was removed from collection 'kubernetes.core' version 0.1.0.",
    }
  end
end
