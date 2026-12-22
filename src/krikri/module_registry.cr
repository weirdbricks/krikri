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

    # List of available (implemented) plugins - using FQCN. Almost all of
    # these are ansible.builtin.* (bundled with ansible-core); two
    # exceptions verified against a ansible-core install (not
    # assumed): authorized_key lives in the separate ansible.posix
    # collection, and archive/unarchive live in community.general - neither
    # ships with ansible-core itself. `json_file` is not an Ansible module
    # at all: it is krikri's own extension (issue #1835, see its entry).
    # A Set, not an Array: this is membership-tested once per task in
    # parse_task and again per task in validate, and a linear scan of 44
    # entries is the wrong shape for a lookup table even where the cost
    # is unmeasurable.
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
      # dnf5 (0.9.1279): the libdnf5-backed successor to dnf, added as a
      # distinct ansible.builtin module in ansible-core 2.19. Shares
      # yumdnf_argument_spec with dnf but no backend-selection option, so
      # it gets its own plugin rather than a use_backend branch (see
      # plugins/dnf5.cr).
      "ansible.builtin.dnf5",
      "ansible.builtin.yum",
      "ansible.builtin.package",
      "ansible.builtin.debug",
      "ansible.builtin.command",
      "ansible.builtin.setup",
      # gather_facts (0.9.1351): Ansible also lets `gather_facts`
      # be invoked as an ordinary task action (it delegates to setup
      # with the task's gather_subset/gather_timeout/fact_path/filter)
      # - useful for re-gathering mid-play or gathering with different
      # subsets than the play-level keyword used. krikri only ever
      # implemented the play-level `gather_facts:` setting, so a direct
      # task was skipped and the run exited rc=4 with "unavailable
      # modules" (found by krikri-playbook-generator, seed 42).
      # Registered as its own FQCN with its own plugin binary (same
      # FactsGatherer body as setup) rather than a MODULE_ALIASES entry,
      # so the task's _module_name echoes the invoked spelling and the
      # registry cross-check spec's binary pairing stays uniform. See
      # plugins/gather_facts.cr.
      "ansible.builtin.gather_facts",
      # facts: - the binary exists (plugins/facts.cr, built and uploaded
      # by plugin_manager's own facts-gathering path) and the engine's
      # own gather path runs it directly, so the entry pairs with that
      # binary (registry cross-check spec). A TASK naming `facts:` is
      # refused at parse time like ansible-core 2.21.6 refuses it (the
      # 2.21 removal of setup's alias, no redirect: the
      # REMOVED_MODULE_TOMBSTONES entry below is consulted ahead of
      # resolution) - do not "fix" that refusal back into a run: real
      # aborts the whole playbook with rc=4, even behind `when: false`
      # (issues #3114 and #3116). The binary keeps its direct coverage
      # in test/integration/facts_test.cr.
      "ansible.builtin.facts",
      "ansible.builtin.package_facts",
      # mount_facts (0.9.1279): the ansible-core 2.18 successor to setup's
      # ansible_mounts, returning mount_points/aggregate_mounts from a
      # configurable source list. A distinct callable module from setup,
      # so it needs its own registration (see plugins/mount_facts.cr).
      "ansible.builtin.mount_facts",
      "ansible.posix.selinux",
      # patch (issue #2484): applies a patch file with GNU patch, its src:
      # looked up in the role's own files/ dir unless remote_src: is true
      # (the controller-side half is TaskExecutor#stage_patch_src). Without
      # it every role that patches a source before building it - juju4.
      # ipsumdump's SIOCGSTAMP fix, ahead of the role's own make - had that
      # task dropped as an unimplemented plugin, so the build compiled
      # unpatched source and failed, diverging every later task too. See
      # plugins/patch.cr.
      "ansible.posix.patch",
      # synchronize (0.9.916): rsync-wrapper module, Ansible's most
      # common way to move files between hosts. Controller-side by nature
      # (see SynchronizeActionPlugin's own comment) - listed here plus
      # plugins/synchronize.cr/binary so the task isn't dropped at parse
      # time and the registry cross-check spec stays consistent.
      "ansible.posix.synchronize",
      "community.general.pam_limits",
      "community.general.apache2_module",
      "community.general.capabilities",
      "community.general.make",
      "ansible.builtin.user",
      "ansible.builtin.group",
      "ansible.builtin.git",
      "ansible.builtin.pip",
      # community.general, not ansible.builtin - Ansible's own gem
      # module has always lived in that collection, never ansible-core.
      # Registered under the wrong namespace before, so a role writing
      # the (correct, and far more common in practice) fully-qualified
      # `community.general.gem:` form - as opposed to the bare `gem:`
      # short name, which happened to still resolve via
      # MODULE_SEARCH_COLLECTIONS regardless of which FQCN this was
      # registered under - got "Plugin not available" and the whole
      # task silently dropped, even though plugins/gem.cr is a real,
      # working plugin. Found via robertdebock.travis's own "install
      # travis" task (`community.general.gem: {name: travis, ...}`).
      "community.general.gem",
      "ansible.builtin.cron",
      # cronvar lives in community.general, not ansible-core -
      # ansible-core's own ansible_builtin_runtime.yml redirects the
      # legacy `ansible.builtin.cronvar` spelling to it (so the built-in
      # spelling below stays registered), but the CANONICAL FQCN every
      # role and generator writes is community.general.cronvar. That was
      # missing here, so every such task was dropped as "Plugin not
      # available" and reported as a silent `skipping:` (kpg32 seed-32:
      # 15/15 cronvar playbooks, 0/15 matching, because the task never
      # ran at all). Both spellings resolve to the same cronvar binary.
      "community.general.cronvar",
      "ansible.builtin.cronvar",
      "ansible.posix.acl",
      # ansible.builtin.acl (0.9.1119): same legacy-redirect shape as
      # ansible.builtin.mount below - acl lives in ansible.posix, and
      # ansible-core's own ansible_builtin_runtime.yml transparently
      # redirects the ansible.builtin. spelling, so a task written with
      # the builtin FQCN must reach the same plugin instead of being
      # dropped as "Plugin not available". Both spellings registered;
      # get_local_plugin_path strips both prefixes to the same binary.
      "ansible.builtin.acl",
      "ansible.posix.authorized_key",
      # ansible.builtin.authorized_key (0.9.941): ansible-core ships a
      # legacy redirect so the historically-core `authorized_key` module
      # still resolves under `ansible.builtin.` even though the actual
      # implementation moved to ansible.posix years ago - the
      # ome.local_accounts round (400072) hard-stopped on the builtin
      # spelling while ansible-playbook ran it fine. Both spellings
      # are registered; simple_plugin_name strips both prefixes to the
      # same `authorized_key` plugin binary.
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
      # sefcontext (0.9.955): persistent SELinux file-context mapping via
      # `semanage fcontext` (ansible-lockdown rhel8_stig round 410191
      # hard-stopped on the FQCN spelling). See plugins/sefcontext.cr.
      "community.general.sefcontext",
      # community.general.xml (0.9.958): xpath-based XML file editor
      # (alvistack/buluma Atlassian-stack roles hard-stopped on the FQCN
      # spelling - 6 distinct roles in the tested corpus, and public
      # GitHub code search shows ~4.5x the usage of ini_file). Bare `xml:`
      # resolves via MODULE_SEARCH_COLLECTIONS. See plugins/xml.cr.
      "community.general.xml",
      "ansible.builtin.deb822_repository",
      "ansible.posix.mount",
      # ansible.builtin.mount (round 601105, Appsilon.mount_efs): mount
      # moved out of ansible-core into ansible.posix years ago, and
      # ansible-core's own ansible_builtin_runtime.yml transparently
      # redirects the old core FQCN to ansible.posix.mount on every
      # current controller - krikri had no equivalent alias, so a task
      # spelling out the legacy name hard-stopped even though the
      # plugin (mount.cr) is fully implemented under the other FQCN.
      # Same fix shape as ansible.builtin.authorized_key above.
      "ansible.builtin.mount",
      "ansible.posix.sysctl",
      # ansible.builtin.sysctl (0.9.1552): same legacy-redirect shape as
      # ansible.builtin.mount above - sysctl lives in ansible.posix, and
      # ansible-core's own ansible_builtin_runtime.yml transparently
      # redirects the builtin spelling, so a task written as
      # `ansible.builtin.sysctl:` reached the graceful unavailable-module
      # skip instead of the implemented sysctl plugin (artem_shestakov.
      # nginx round 5214000: real ran the task, krikri skipped it).
      "ansible.builtin.sysctl",
      "community.general.ufw",
      "ansible.posix.firewalld",
      # firewalld_info (round 5460373 deekayen.ping): the read-only
      # companion to firewalld - gathers zone state over D-Bus into a
      # registered `firewalld_info` dict. Its absence made the
      # "read the zone settings" task an unavailable-module skip whose
      # registered result then lacked the `firewalld_info` key the
      # role's later tasks dereference. See plugins/firewalld_info.cr.
      "ansible.posix.firewalld_info",
      "ansible.builtin.iptables",
      "ansible.builtin.debconf",
      "ansible.builtin.async_status",
      "community.docker.docker_image",
      "community.docker.docker_network",
      "community.docker.docker_network_info",
      "community.docker.docker_container",
      # docker_volume (issue #1611, lexa-uw.mailserver): the role's
      # "Create volumes for mail data" task was dropped as an
      # unimplemented plugin - krikri skipped all three loop items and
      # ran on to the next task's fatal (rc=4), where real ran the
      # module and failed it on the unreachable daemon (rc=2). See
      # plugins/docker_volume.cr.
      "community.docker.docker_volume",
      # KNOWN_MISSING's former "unimplemented collection modules" entry
      # (mrlesmithjr.blocky): docker_compose_v2 drives the `docker
      # compose` v2 CLI - see plugins/docker_compose_v2.cr.
      "community.docker.docker_compose_v2",
      # docker_compose_v2_pull (issue #2502, frack113.ludus_ghosts_server):
      # the role's "Pull images" task was dropped as an unimplemented
      # plugin, where real ran `docker compose pull` and failed the task on
      # the images it could not reach - so the task flipped skipping ->
      # fatal, and with it the recap and the exit code. See
      # plugins/docker_compose_v2_pull.cr.
      "community.docker.docker_compose_v2_pull",
      "community.mysql.mysql_db",
      "community.mysql.mysql_user",
      "community.mysql.mysql_info",
      "community.mysql.mysql_query",
      # dev-sec's own mysql_hardening role writes every mysql module
      # under this FQCN instead of community.mysql.* - a real, distinct
      # collection namespace (not a typo in this repo), so both need
      # their own AVAILABLE_PLUGINS entries; get_local_plugin_path's own
      # FQCN-stripping regex strips both prefixes down to the same
      # plugin binary names.
      "ansible.mysql.mysql_db",
      "ansible.mysql.mysql_user",
      "ansible.mysql.mysql_info",
      "ansible.mysql.mysql_query",
      "community.postgresql.postgresql_db",
      "community.postgresql.postgresql_user",
      "community.postgresql.postgresql_privs",
      # postgresql_query (0.9.956): arbitrary SQL over the same
      # crystal-pg wire-protocol connection as the rest of the
      # collection (consensys.web3signer round 400078 hard-stopped on
      # the bare `postgresql_query:` spelling). See
      # plugins/postgresql_query.cr.
      "community.postgresql.postgresql_query",
      "community.crypto.openssl_dhparam",
      "community.crypto.openssl_privatekey",
      "community.crypto.openssl_csr",
      "community.crypto.x509_certificate",
      "community.crypto.openssl_pkcs12",
      "community.crypto.openssh_keypair",
      # The read-only/generator half of the collection - the *_info
      # modules and get_certificate were called out as "cheap if a role
      # ever needs them" in KNOWN_MISSING.md; openssl_publickey is the
      # one generator module that completes the key-generation family.
      "community.crypto.openssl_privatekey_info",
      "community.crypto.x509_certificate_info",
      "community.crypto.openssl_publickey_info",
      "community.crypto.openssl_csr_info",
      "community.crypto.openssl_publickey",
      "community.crypto.get_certificate",
      "community.general.modprobe",
      # kernel_blacklist (0.9.951): `blacklist <module>` entry management
      # in /etc/modprobe.d/ (grycap.im round 410111 hard-stopped on it
      # where ansible-playbook ran 844s of the role cleanly). Pure
      # file editing - see plugins/kernel_blacklist.cr.
      "community.general.kernel_blacklist",
      "community.general.pamd",
      "community.general.htpasswd",
      "community.general.ini_file",
      # json_file (issue #1835): a krikri EXTENSION, not an Ansible module -
      # neither ansible-core nor community.general has a JSON file editor
      # (only the in-memory json_query/json_patch filters), so a task using
      # it under ansible-playbook fails with "couldn't resolve
      # module/action". Deliberately registered under the BARE name (a name
      # no Ansible module uses, so it can never shadow one this engine
      # should implement instead) rather than a fabricated FQCN. See
      # plugins/json_file.cr.
      "json_file",
      "community.general.timezone",
      # ansible.builtin.timezone (round 601463, jtprogru.configure_timesyncd):
      # same legacy-core-FQCN redirect story as ansible.builtin.mount
      # above - timezone moved to community.general years ago and
      # ansible-core still redirects the old core spelling to it.
      "ansible.builtin.timezone",
      # ansible.builtin.homebrew (issue #777, rooland-provisioning.git-gpg):
      # ansible-core's own builtin runtime redirects the builtin spelling to
      # community.general.homebrew and RUNS it (live-verified vs 2.19.11), so
      # the graceful unavailable-module skip diverged - real fails the task
      # with get_bin_path's "Failed to find required executable \"brew\""
      # and stops the play (rc=2) where krikri skipped and moved on (rc=4).
      # plugins/homebrew.cr ports that module; the community.general FQCN is
      # registered below (issue #2472).
      "ansible.builtin.homebrew",
      # community.general.homebrew (issue #2472, wayofdev.dock on ubuntu):
      # the FQCN spelling used to be left unregistered, so a role writing
      # it explicitly got the unavailable-module skip where real runs the
      # collection module - "'Dockutil | Install for macOS using brew' uses
      # unimplemented plugin: community.general.homebrew", skipping:, rc=4
      # against real's failed brew lookup and rc=2. Whether the task aborts
      # the host is what the rest of the play hangs on: krikri carried on
      # into the role's remove.yml and failed there instead. Both spellings
      # now reach plugins/homebrew.cr.
      "community.general.homebrew",
      # ansible.builtin.homebrew_cask (issue #1587,
      # rooland-provisioning.atom-editor): the same builtin-runtime redirect
      # (ansible_builtin_runtime.yml sends it to
      # community.general.homebrew_cask) and the same symptom - real runs
      # the module, which fails get_bin_path's brew lookup on a Linux host,
      # while krikri skipped the task ("uses unimplemented plugin") and
      # exited rc=4. plugins/homebrew_cask.cr ports that module, so the
      # canonical FQCN is registered beside the builtin one for the same
      # reason as homebrew above (#2472).
      "ansible.builtin.homebrew_cask",
      "community.general.homebrew_cask",
      # osx_defaults (issue #2238, ayltai.macos_setup): ansible-core's own
      # runtime redirect sends the bare `osx_defaults:` every macOS role
      # writes to community.general.osx_defaults, and real RUNS it - on a
      # Linux host the module's constructor fails the task with "Unable to
      # locate defaults executable." and drops the host (rc=2), while krikri
      # skipped it as an unimplemented plugin and carried the rest of the
      # role to an engine-limit exit 4. plugins/osx_defaults.cr ports the
      # argspec and that probe. The bare spelling resolves through the
      # community.general prefix strip, so only the FQCN is listed.
      "community.general.osx_defaults",
      "community.general.npm",
      # redis (issue #2229, claranet.redis): the role's "ensure redis conf
      # is set without password" loop was dropped as an unimplemented
      # plugin - krikri skipped all thirteen keys and exited 4 where real
      # Ansible answered `ok` for each one under --check. See
      # plugins/redis.cr.
      "community.general.redis",
      # dconf (issue #2391, ccdc.build_machine_desktop_environment):
      # "Disable idle screen lock" is a community.general.dconf loop, and
      # krikri answered every item `skipping:` plus the engine-limit exit 4
      # where real ran the module and reported changed/ok per dconf's own
      # database (its --check block: ansible `skipped=4 exit 0` against
      # krikri's `skipped=5 exit 4`). The bare `dconf:` spelling resolves
      # through the community.general prefix strip, so only the FQCN is
      # listed. See plugins/dconf.cr.
      "community.general.dconf",
      "community.general.alternatives",
      # ansible.builtin.alternatives (round 601430, T2L.php): same
      # legacy-core-FQCN redirect story as ansible.builtin.mount above -
      # alternatives moved to community.general years ago and
      # ansible-core still redirects the old core spelling to it.
      "ansible.builtin.alternatives",
      "community.general.filesystem",
      # lvol (0.9.929): LVM logical volume management, one native port
      # registered under both FQCNs seen in the wild - real roles write
      # both spellings (ansible.builtin.lvol in ome.lvm_partition,
      # community.general.lvol in ome.docker, same module either way),
      # and simple_plugin_name strips both namespaces to the same
      # `lvol` plugin binary.
      "ansible.builtin.lvol",
      "community.general.lvol",
      # parted/lvg (0.9.1151): disk partition and LVM volume-group
      # management from the round-811000 open-gaps list (liksi.
      # mount_data_disk wrote bare `parted:`/`lvg:`; community.general
      # is already in MODULE_SEARCH_COLLECTIONS so the bare spellings
      # resolve). See plugins/parted.cr and plugins/lvg.cr.
      "community.general.parted",
      "community.general.lvg",
      # snap (issue #1775, babisk.kubectl on ubuntu): snap is Ubuntu's own
      # package manager, not a SUSE/Arch-only branch, and snap.py declares
      # supports_check_mode=True - real RUNS it under --check (answering
      # ok for an already-installed snap) where the unavailable-module
      # path skipped the task and exited 4, so the role's kubectl task
      # never ran on a target this engine supports. See plugins/snap.cr.
      "community.general.snap",
      # zfs (issue #2531): real executes the module, whose Zfs constructor
      # probes get_bin_path("zfs"/"zpool", required=True) - on a host
      # without ZFS utils that is a task failure where the
      # unavailable-module skip let the play continue. The port is a
      # full port (see plugins/zfs.cr); the bare spelling resolves
      # through MODULE_SEARCH_COLLECTIONS.
      "community.general.zfs",
      # zypper (issue #1850, billyrayvalentine.susefirewall on rocky):
      # real executes the module under --check, and its command builder
      # probes get_bin_path("zypper", required=True) - on a host without
      # zypper that is a task failure, where the unavailable-module skip
      # let the play continue and ended in exit 4. The port is the
      # argument-validation + probe surface (see plugins/zypper.cr and
      # KNOWN_MISSING.md); the bare spelling resolves through
      # MODULE_SEARCH_COLLECTIONS.
      "community.general.zypper",
      # zypper_repository (issue #2636, the kpg rotation's own
      # zypper_repository playbooks): real RUNS the module, so the
      # unavailable-module skip diverged on every invocation - the
      # supports_check_mode=False gate skips with its own message where a
      # conditional skip cannot, and every other run reached
      # get_zypper_version's get_bin_path("zypper", required=True) probe.
      # The port is the whole module (see plugins/zypper_repository.cr and
      # KNOWN_MISSING.md); the bare spelling resolves through
      # MODULE_SEARCH_COLLECTIONS.
      "community.general.zypper_repository",
      # community.rabbitmq.rabbitmq_plugin (issue #2228, mrlesmithjr.rabbitmq
      # on rocky): real RUNS the collection module, whose RabbitMqPlugins
      # constructor probes get_bin_path("rabbitmq-plugins", required=True) -
      # on a host without a RabbitMQ install that is a task failure that
      # stops the host, where the unavailable-module skip let the play
      # continue and ended in exit 4 with every later task diverging too.
      # The port is the whole module since issue #2631 (a probe-only port
      # answered a plain ok on any host that HAS rabbitmq-plugins, where real
      # lists the enabled plugins and enables/disables them). See
      # plugins/rabbitmq_plugin.cr and KNOWN_MISSING.md.
      "community.rabbitmq.rabbitmq_plugin",
      # dnf_config_manager (issue #2424, cmusei.silk's cmusei.fixbuf
      # dependency on rocky): "Ensure the crb repository is enabled on
      # rockylinux & alma" is a community.general.dnf_config_manager task
      # and real RUNS it (changed on the cold run, ok on the warm one)
      # where krikri skipped it as an unimplemented plugin - so the role's
      # next `package:` task then failed on the packages only crb carries
      # (doxygen, libpcap-devel, swig) and every later block diverged too.
      # The module only drives the /usr/bin/dnf CLI (no python-dnf
      # bindings), so plugins/dnf_config_manager.cr is a full port; the
      # bare spelling resolves through MODULE_SEARCH_COLLECTIONS'
      # community.general entry.
      "community.general.dnf_config_manager",
      # composer (issue #1797, marsante.ansible_role_medshakeehr on
      # ubuntu): composer.py declares check_mode support (it appends
      # --dry-run when the composer command advertises one), so real RUNS
      # the role's "Composer update"/"Composer upgrade" tasks under
      # --check - answering ok on a converged project - where the
      # unavailable-module path skipped them and exited 4. That skip also
      # left the role's vendor/ uninstalled on the krikri host, so the
      # role's own install.php task failed and every task after it
      # diverged too. See plugins/composer.cr.
      "community.general.composer",
      # ansible.builtin.composer: ansible-core's own ansible_builtin_runtime
      # redirects the builtin spelling to community.general.composer and
      # runs it (live-verified: a task spelling `ansible.builtin.composer:`
      # answers ok), so leaving it unregistered drops a task real executes.
      # Same shape as the ansible.builtin.timezone/homebrew entries above.
      "ansible.builtin.composer",
      # deploy_helper (issue #2003, mbaran0v
      # .ansible_role_prometheus_nginxlog_exporter on rocky): ansible-core
      # 2.21 moved the module out of ansible.builtin - its own
      # ansible_builtin_runtime.yml redirects the bare spelling to
      # community.general.deploy_helper - and real RUNS it, answering
      # changed on the cold run and ok on the warm one. krikri skipped the
      # task as an unimplemented plugin, so the `deploy_helper` fact the
      # role's install.yml is written around never existed and the next
      # `file: dest: "{{ deploy_helper.new_release_path }}"` task failed
      # with "'deploy_helper' is undefined" (rc=4 vs real's 0). See
      # plugins/deploy_helper.cr.
      "community.general.deploy_helper",
      "ansible.builtin.deploy_helper",
      # dpkg_divert (0.9.929): Debian file-diversion management
      # (ansible-lockdown ubuntu24 CIS and MindPointGroup debian11 CIS
      # rounds both hard-stopped on it). Debian-family only by nature -
      # the plugin's dpkg-divert --version probe fails cleanly elsewhere.
      "community.general.dpkg_divert",
      # locale_gen (0.9.931): Debian/Ubuntu locale generation
      # (Oefenweb.locales round 210720 hard-stopped on it). Drives
      # /etc/locale.gen + locale-gen on the target.
      "community.general.locale_gen",
      # flatpak / flatpak_remote (issue #1774, alvistack.firefox): both
      # tasks were unavailable-module skips where real ran the module and
      # failed it with "Executable 'flatpak' was not found on the system."
      # (failed=1, rc=2 vs krikri's skipped=2, rc=4). flatpak_remote
      # drives the remote-add/remote-list/remote-modify/remote-delete
      # commands, flatpak the list/install/update/uninstall family - see
      # plugins/flatpak_remote.cr and plugins/flatpak.cr.
      "community.general.flatpak",
      "community.general.flatpak_remote",
      # mail (0.9.1627): SMTP mail sending (deekayen.log_mailer round
      # 5460362 - the role's "Send e-mail, attaching files." task was an
      # unavailable-module skip where real ran the module and failed on
      # the SMTP round trip). Pure SMTP client + MIME multipart - see
      # plugins/mail.cr for the smtplib semantics it reproduces.
      "community.general.mail",
      # virt_net (0.9.954): libvirt network management via the virsh CLI
      # (mattgeddes.libvirt_kvm round 410102 and ovirt.hosted_engine_setup
      # round 410038 both hard-stopped on the bare `virt_net:` spelling).
      # Registered bare - community.libvirt is not in simple_plugin_name's
      # strip list - with the FQCN spelling mapped through MODULE_ALIASES.
      "virt_net",
      # virt_pool: libvirt storage-pool management via the virsh CLI
      # (ghyde.libvirt round29913554 calls `command: list_pools` in
      # check mode and branches on the registered list; dropping the task
      # made the block's `when:` fatal where real answered ok, issue
      # #1360).
      "virt_pool",
      # nsupdate (0.9.936): RFC2136 dynamic-DNS record management -
      # native wire-format + TSIG port (no dnspython); talks to a real
      # DNS server, so only the parameter-validation failures are
      # unit-spec'd.
      "community.general.nsupdate",
      # easy_install (0.9.941): legacy Python library installs via
      # easy_install, virtualenv support included (cchurch.virtualenv
      # round 300033 calls it). install-only by nature - the Ansible module
      # has no absent state either.
      "community.general.easy_install",
      # cpanm: Perl module installs (systemli.spamassasin's DMARC plugin).
      "community.general.cpanm",
      # mysql_variables (0.9.942): MySQL/MariaDB global variable query/
      # set over the wire protocol, same shared connection path as the
      # other community.mysql plugins (Oefenweb.percona_server round
      # 310090 calls it). The FQCN-stripping regex already maps both
      # community.mysql. and ansible.mysql. spellings to the binary.
      "community.mysql.mysql_variables",
      # mysql_variables under the collection's new namespace: ansible-core
      # 2.21's community.mysql is a redirect-only shell, so real ansible
      # ships (and ansible-doc lists) ansible.mysql.mysql_variables. Without
      # this entry krikri dropped the task as "uses unimplemented plugin"
      # and the generator's rotation could never exercise it.
      "ansible.mysql.mysql_variables",
      # docker_login (0.9.943): registry authentication stored in the
      # docker CLI config file (oasis_roles.molecule_docker_ci round
      # 300108 calls it). Credential validation/storage goes through the
      # docker CLI's own login; the idempotent no-op and state=absent
      # erase are pure config.json handling.
      "community.docker.docker_login",
      # current_container_facts (0.9.945): in-container detection fact
      # module (collivier.xtesting round 300010 calls it) - reads
      # /proc/self/cpuset + /proc/self/mountinfo wherever the plugin
      # process runs and sets the ansible_module_container_* facts.
      "community.docker.current_container_facts",
      # podman_image (0.9.946): podman image pull/remove (ikke_t
      # .podman_container_systemd round 300134 pulls through it).
      # containers.podman needed its own prefix strip in
      # PluginManager.simple_plugin_name - it's not one of the
      # collection-search namespaces below.
      "containers.podman.podman_image",
      # podman_container (issue #1156, full port #3148): thulium_drake
      # .gitea_runner's state=quadlet task - the whole 1.17.0 module is
      # ported (argument validation, executable probe, image pull, the
      # container state machine, quadlet/systemd writers; see
      # plugins/podman_container.cr and the 3148 divergence cases).
      "containers.podman.podman_container",
      # iam_user_info (0.9.947): IAM user lookup over the signed Query
      # API (deekayen.iam_access_simulation round 300141 calls it) - the
      # same direct-API contract as the ec2_* cluster, via its own
      # plugin_helpers/iam_api.cr (iam.amazonaws.com, Version
      # 2010-05-08, service "iam" - not EC2's host/version). No plugins/
      # EC2-API-compatible region logic: IAM is a global service.
      "amazon.aws.iam_user_info",
      "iam_user_info",
      # ansible.builtin.sysvinit (issue #900, kpg sysvinit chaos): the
      # SysV service-management module - real runs it and its
      # AnsibleModule init fails the task on the required_one_of
      # [['state', 'enabled']] check whenever a task passes only name:,
      # while krikri took the graceful unavailable-module skip and exited
      # rc=4. plugins/sysvinit.cr ports the module.
      "ansible.builtin.sysvinit",
      "ansible.builtin.service_facts",
      "ansible.builtin.slurp",
      # No plugins/reboot.cr - handled entirely on the controller by
      # TaskExecutor#execute_reboot (see that method's own comment for
      # why: unlike every other module, its process can't run ON the
      # target, since the target is about to reboot out from under it).
      # Listed here only so a reboot: task isn't silently dropped at
      # parse time as "Plugin not available".
      "ansible.builtin.reboot",
      "ansible.builtin.set_fact",
      # add_host (0.9.960): controller-only action plugin that mutates the
      # run's shared in-memory inventory (like group_by:/set_stats: below,
      # there is NO plugins/add_host.cr - Ansible's own add_host has
      # no target-side module either, so there is nothing to execute on a
      # target). Listed here so the task isn't silently dropped at parse
      # time as "Plugin not available"; see AddHostActionPlugin.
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
      # group_by:/set_stats: - no plugins/*.cr binary at all, same as
      # ansible.builtin.reboot above (see TaskExecutor#execute_group_by/
      # #execute_set_stats's own comments for why - both are handled
      # entirely controller-side). Listed here only so the task isn't
      # silently dropped at parse time as "Plugin not available".
      "ansible.builtin.group_by",
      "ansible.builtin.set_stats",
      "ansible.builtin.dpkg_selections",
      "ansible.builtin.subversion",
      "ansible.builtin.expect",
      "community.general.git_config",
      # gantsign.git_credential_manager calls it with the ansible.builtin.
      # prefix (round 191: rc=4 "unavailable modules" despite the plugin
      # existing since 0.9.489 under its community.general name) -
      # simple_plugin_name strips both namespaces to the same binary.
      "ansible.builtin.git_config",
      "community.general.sudoers",
      "community.general.dnf_versionlock",
      # yum_versionlock (the yum-era sibling of dnf_versionlock above):
      # add/delete package locks via the yum-plugin-versionlock package.
      # Registered bare alongside the FQCN - simple_plugin_name strips
      # both spellings to the same `yum_versionlock` binary (and the bare
      # spelling would also resolve through MODULE_SEARCH_COLLECTIONS'
      # community.general entry, as dnf_versionlock's does).
      "yum_versionlock",
      "community.general.yum_versionlock",
      "community.docker.docker_image_build",
      "amazon.aws.ec2_metadata_facts",
      # amazon.aws EC2 management modules (the signed-Query-API cluster
      # sharing src/krikri/plugin_helpers/ec2_api.cr): ec2_key,
      # ec2_security_group, the lifecycle module ec2_instance (via
      # plugin_helpers/ec2_instance.cr), and the three read-only lookups
      # (ec2_vpc_subnet_info/ec2_vpc_net_info/ec2_ami_info via
      # plugin_helpers/ec2_info.cr) - the whole cluster is now in.
      # Bare short names are listed alongside the FQCNs because
      # roles write `ec2_key:` unqualified far more often than fully
      # qualified, and amazon.aws is not in MODULE_SEARCH_COLLECTIONS
      # (Ansible resolves bare AWS module names through its own
      # auto-aliasing, not collection search).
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
      # The arbitrary-Python-module runner's internal dispatch name -
      # NOT a module real playbooks call. A task whose module resolves
      # to nothing keeps the graceful unavailable_module path (since
      # 0.9.1050 - see the parse_task call site); when the executor's
      # PythonModuleRunner.find_source finds a role-private
      # `library/<name>.py` source for it, TaskExecutor dispatches it
      # to the py_module plugin with the source embedded, running it
      # on the target with the target's own python3 - see
      # PythonModuleRunner's own comment.
      "ansible.builtin.py_module",
    }

    # The collections a bare (non-FQCN) module name resolves against, in
    # Ansible's own default search order - `getent:` (no `ansible.
    # builtin.` prefix) is extremely common in real-world playbooks/roles
    # (dev-sec's own molecule test fixtures use it, unlike the role's own
    # tasks, which are always fully qualified) and previously only ever
    # matched AVAILABLE_PLUGINS verbatim, so any bare name failed outright
    # ("Plugin not available: getent") even though the qualified form
    # works fine. None of AVAILABLE_PLUGINS' short names collide across
    # collections, so the search order only matters for documentation
    # purposes here, not correctness.
    MODULE_SEARCH_COLLECTIONS = [
      "ansible.builtin", "ansible.legacy", "ansible.posix",
      "community.general", "community.docker", "community.mysql", "community.postgresql",
      # community.crypto (round 188): openssl_privatekey, openssl_csr,
      # x509_certificate, openssl_pkcs12, openssh_keypair. Roles write
      # the bare short names (`openssl_privatekey:`, `openssl_csr:`, ...),
      # and Ansible auto-resolves them to `community.crypto.<name>`
      # via the collection aliasing mechanism. Without this entry, the
      # `MODULE_SEARCH_COLLECTIONS` loop in #resolve_module_name never
      # tries the `community.crypto.` prefix, the bare name is
      # unresolvable, and the task is dropped with a
      # "uses unimplemented plugin" warning (the plugin source and
      # binary both exist - the lookup just didn't find them).
      # Verified against weareinteractive.openssl's own `openssl_privatekey:`
      # / `openssl_csr:` / `openssl_certificate:` task names:
      # ansible-core 2.19.4 resolves them; crystal 0.9.622 warned and
      # skipped.
      "community.crypto",
      # containers.podman (issue #2197): smlloyd.minio_podman writes the
      # bare `podman_image:` (the collection's other modules are written
      # the same way in real roles). Ansible resolves the bare name
      # against the installed collection and RUNS the module -
      # live-verified vs 2.21.6, where the task does reach podman and
      # fails on the pull itself. Without this entry the resolver never
      # tries the `containers.podman.` prefix, so the task was dropped
      # as "uses unimplemented plugin" and reported as `skipping:` even
      # though plugins/podman_image.cr exists - which also turned the
      # role's `when: image_pulled.changed` successor task into a skip
      # instead of the failure Ansible stops the play at.
      "containers.podman",
      # community.rabbitmq (issue #3190): kurron.rabbitmq writes the bare
      # `rabbitmq_plugin:` spelling, which ansible-core's builtin runtime
      # redirects onto community.rabbitmq.rabbitmq_plugin (the module ported
      # for #2228/#2631). Without this entry the resolver never tries the
      # `community.rabbitmq.` prefix, so under --check the task took the
      # unavailable-module skip and the host went on to later tasks where
      # real stopped at the module's rabbitmq-plugins probe failure.
      "community.rabbitmq",
    ]

    # Modules whose bare-string task arg is a raw command line, not
    # free-form key=value params - see the yaml.as_s? branch of
    # #parse_module_params. Bare "command"/"shell" is included
    # defensively alongside the resolved FQCN forms, in case this is
    # ever reached before module_name resolution.
    #
    # This is exactly ansible-core's FREEFORM_ACTIONS (constants.py's
    # MODULE_REQUIRE_ARGS plus WIN_MOVED, prefixed by add_internal_fqcns)
    # because it also decides parse_kv's check_raw for the legacy k=v
    # merge deprecation: a module missing from here has its free-form
    # string read as `key=value` params, so a PowerShell command line's
    # own `/InstallationType=AllUsers` tokens were named in a
    # deprecation real never prints for win_shell (issue #2524,
    # dockpack.base_conda's `win_shell: ... /AddToPath=1 /S /D=...`
    # beside `args:`).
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

    # raw: is an ACTION plugin with no module side - its run() hands the
    # command straight to the CONNECTION (ansible/plugins/action/raw.py's
    # _low_level_execute_command), so real transfers no module and
    # requires nothing runnable on the target. That is what raw exists
    # for: bootstrapping a host that cannot run modules yet, e.g.
    # `raw: apt-get install -y python3` on a bare image (issue #2795).
    # TaskExecutor dispatches these names over the transport directly
    # (execute_raw_direct); the MODULE_ALIASES entry below only keeps
    # name resolution and the shell-shaped argspec working, and
    # PluginManager's pre-upload pass skips them.
    RAW_ACTION_MODULES = {
      "raw", "ansible.builtin.raw", "ansible.legacy.raw",
    }

    # Ansible module aliases - a second FQCN (or bare name) that
    # resolves to the exact same module, not merely a similarly-named
    # one. `systemd_service` was added in ansible-core 2.12 as the
    # "correct" name (`systemd` was ambiguous with `systemd_service`/
    # `systemd_socket`... at the time only one of each ever shipped);
    # `systemd` is still kept as a working alias, and real-world roles
    # use both spellings interchangeably (konstruktoid/ansible-role-
    # hardening's own tasks write `ansible.builtin.systemd_service` 19
    # times across 14 files, never the bare `ansible.builtin.systemd`
    # this codebase's plugin is actually named after). Checked before
    # the AVAILABLE_PLUGINS/MODULE_SEARCH_COLLECTIONS lookups below, so
    # both spellings resolve to the one real plugin binary.
    MODULE_ALIASES = {
      "systemd_service"                 => "ansible.builtin.systemd",
      "ansible.builtin.systemd_service" => "ansible.builtin.systemd",
      "ansible.legacy.systemd_service"  => "ansible.builtin.systemd",
      # raw: has no krikri plugin binary of its own: TaskExecutor runs it
      # over the connection itself (see RAW_ACTION_MODULES). The alias
      # keeps the shell-shaped argspec and name resolution working for
      # the parts of the engine that never reach that dispatch - but a
      # raw task must never actually upload or execute this binary, or
      # bootstrapping a host that cannot run modules fails (issue #2795).
      "raw"                 => "ansible.builtin.shell",
      "ansible.builtin.raw" => "ansible.builtin.shell",
      "ansible.legacy.raw"  => "ansible.builtin.shell",
      # ansible.mariadb's mariadb_db/mariadb_user are functionally
      # byte-identical forks of community.mysql's mysql_db/mysql_user
      # (same argument spec, same defaults, same wire-protocol
      # implementation, same CLI dump/import flags - verified against
      # both collections' actual sources), so - same call as raw: above -
      # they alias straight onto the existing plugin binaries rather
      # than shipping near-duplicates. fauust.mariadb (round 6002) calls
      # the FQCN forms. The aliases are unconditional, like every other
      # MODULE_ALIASES entry: krikri runs the community.mysql port for all
      # four spellings. (Real only resolves them where ansible.mariadb is
      # installed and refuses all four at playbook load without it, issue
      # #499 - but krikri's behavior does not depend on what the controller
      # has installed, so the alias no longer tracks that collection.)
      "mariadb_db"                   => "community.mysql.mysql_db",
      "mariadb_user"                 => "community.mysql.mysql_user",
      "ansible.mariadb.mariadb_db"   => "community.mysql.mysql_db",
      "ansible.mariadb.mariadb_user" => "community.mysql.mysql_user",
      # openssl_certificate is x509_certificate's old name: the module
      # shipped in ansible-core <= 2.9 as `openssl_certificate`, moved to
      # community.crypto as `x509_certificate` (1.0.0, with the old name
      # as a deprecated redirect), and community.crypto 2.0.0 removed
      # that FQCN redirect - but ansible-core's own builtin runtime
      # (ansible_builtin_runtime.yml) still redirects the bare and
      # ansible.builtin./ansible.legacy. spellings to
      # community.crypto.x509_certificate on every current controller,
      # and community.general redirected its pre-2.0 copy to the same
      # place. Real roles use every one of these spellings
      # (weareinteractive.openssl writes the bare form; round-85002-class
      # trellis/nginx roles write the FQCNs), so all of them resolve
      # onto the existing x509_certificate plugin binary rather than
      # shipping a near-duplicate of it. The BUILTIN-runtime spellings
      # (bare, ansible.builtin./ansible.legacy.) stay permissive: the
      # builtin runtime redirects them onto community.crypto.-
      # x509_certificate, which no tombstone kills. The community.crypto
      # FQCN of the OLD name, though, is tombstoned by community.crypto
      # itself (2.0.0+, REMOVED_MODULE_TOMBSTONES) and real refuses the
      # WHOLE run for it at load time (probed against ansible-core
      # 2.19.11: rc=1, zero tasks run, even behind a false when:), so
      # the alias entry below is deliberately kept dead code for that
      # spelling - the parser's tombstone check fires on the as-written
      # name before this alias is ever consumed.
      "openssl_certificate"                   => "community.crypto.x509_certificate",
      "ansible.builtin.openssl_certificate"   => "community.crypto.x509_certificate",
      "ansible.legacy.openssl_certificate"    => "community.crypto.x509_certificate",
      "community.crypto.openssl_certificate"  => "community.crypto.x509_certificate",
      "community.general.openssl_certificate" => "community.crypto.x509_certificate",
      # openssl_certificate_info is x509_certificate_info's old name,
      # the exact same rename story as openssl_certificate above (shipped
      # pre-collection as openssl_certificate_info, renamed to
      # x509_certificate_info in community.crypto 1.0.0 with the old name
      # as a deprecated redirect). All five spellings resolve onto the
      # existing x509_certificate_info plugin binary. ufz.zammad (round
      # 410129) hard-stopped on the bare spelling.
      "openssl_certificate_info"                   => "community.crypto.x509_certificate_info",
      "ansible.builtin.openssl_certificate_info"   => "community.crypto.x509_certificate_info",
      "ansible.legacy.openssl_certificate_info"    => "community.crypto.x509_certificate_info",
      "community.crypto.openssl_certificate_info"  => "community.crypto.x509_certificate_info",
      "community.general.openssl_certificate_info" => "community.crypto.x509_certificate_info",
      # snap, zypper and make have no entries here: every one of them is a
      # plain redirect ansible-core's own builtin runtime
      # (ansible_builtin_runtime.yml) carries, and real's loader chases it
      # and RUNS the target module. PlaybookParser now follows that baked
      # redirect table for the whole spelling class instead (see
      # resolve_module_name/builtin_runtime_redirect_target), so a
      # hand-copied pair per module is exactly the drift that let
      # `ansible.builtin.gem:` be skipped in issue #2341.
      #
      # community.general's pre-2.0 docker_* FQCNs still need their pairs:
      # that redirect lives in the COLLECTION's meta/runtime.yml, and the
      # baked collection table carries no redirect for it, so the shared
      # hop cannot answer it. Real resolves these spellings and RUNS the
      # module (only docker_compose/docker_service/docker_image_facts are
      # tombstoned instead - see REMOVED_MODULE_TOMBSTONES);
      # salessandri.monero (round 1794677073) writes
      # `community.general.docker_container:` and without these entries the
      # task became an unavailable-module skip in --check mode (recap
      # skipped=1, exit 4) where real ran it and hit its own docker
      # connection failure (failed=1, exit 2). The bare spellings need no
      # entries - community.docker is already in
      # MODULE_SEARCH_COLLECTIONS.
      "community.general.docker_container"    => "community.docker.docker_container",
      "community.general.docker_image"        => "community.docker.docker_image",
      "community.general.docker_network"      => "community.docker.docker_network",
      "community.general.docker_network_info" => "community.docker.docker_network_info",
      # virt_net's collection namespace (see its AVAILABLE_PLUGINS entry).
      "community.libvirt.virt_net"  => "virt_net",
      "community.libvirt.virt_pool" => "virt_pool",
      # json_file (issue #1835) is krikri's own extension, so the only
      # fully-qualified spelling that can exist is krikri's own - and it is
      # an ALIAS rather than a second registration so both spellings echo
      # one module name. ansible.builtin.json_file is deliberately NOT
      # aliased: no such Ansible module exists, and pretending otherwise
      # would hide the playbook's real ansible-playbook failure.
      "krikri.json_file" => "json_file",
    }

    # community.docker's own removal text for docker_compose v1
    # (End-of-Life since July 2022; removed from community.docker in
    # v4.0.0, docker_compose_v2 is the replacement) -
    # ansible-playbook's exact hard-stop wording, verified live against
    # ansible-core 2.19.11. Shared verbatim by all three tombstone
    # spellings (bare, community.general.- and community.docker.-
    # qualified): Ansible echoes the RESOLVED module name, never
    # the as-written spelling, for this one.
    DOCKER_COMPOSE_REMOVAL_MESSAGE = "The 'community.docker.docker_compose' module has been removed. " \
                                     "This module uses docker-compose v1, which is End of Life since July 2022. " \
                                     "Please migrate to community.docker.docker_compose_v2. " \
                                     "This feature was removed from collection 'community.docker' version 4.0.0."

    # Collection-level plugin deprecations that fire at task-load time,
    # keyed by module FQCN: the collection's own meta/runtime.yml
    # plugin_routing deprecation entries - a redirect's warning_text or
    # a moved-content notice - plus the collection that carries the
    # deprecation and the version it will be removed in, live-verified
    # against ansible-core 2.19.11's console output and the installed
    # collections' meta/runtime.yml data. Real resolves a task's module
    # at task-load time and record_deprecation warns there - once per
    # distinct message per run (the Display dedups), with the one-time
    # "Deprecation warnings can be disabled" hint before the first - and
    # every task result the module actually produced carries the
    # `deprecations` entry (TaskExecutor's DeferredWarningContext). The
    # bare (non-FQCN) spellings resolve through MODULE_SEARCH_COLLECTIONS
    # and warn with the RESOLVED FQCN (amazon.aws's bare spellings
    # excepted - that collection is not in MODULE_SEARCH_COLLECTIONS, so
    # its bare names qualify through redirect_deprecation_lookup's own
    # explicit prefix).
    #
    # Only deprecations observable in krikri's own runs belong here,
    # whatever the module's support state: the community.mysql entries
    # redirect to their ansible.mysql.* homes (removal_version 6.0.0,
    # warning_text "Use ansible.mysql.<module> instead." - installed
    # community.mysql 5.0.2), and that includes mysql_replication and
    # mysql_role even though neither is a krikri-supported module: real
    # prints their load-time [DEPRECATION WARNING] alongside the
    # supported modules' ones (the hoplacloud.wordpress round, which
    # diverged on the missing mysql_replication line alone - the
    # warning is observable even though the module never executes; the
    # same reasoning keeps proxmox_kvm here).
    # community.general.proxmox_kvm is not krikri-supported either -
    # only its parse-time stderr deprecation is observable (the
    # inoxio.proxmox_vms role round): community.general moved all
    # proxmox content to community.proxmox and its meta/runtime.yml
    # marks proxmox_kvm deprecated with removal_version 15.0.0,
    # warning_text naming the new home.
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
      # Windows-only module, never executed on a Linux target; the
      # load-time warning still prints (MindPointGroup.windows22_stig round).
      "community.windows.win_audit_policy_system" => {warning_text: "win_audit_policy_system will be removed in a future release of this collection. Use ansible.windows.win_audit_policy_system instead.", collection: "community.windows", version: "4.0.0"},
      # amazon.aws's own rename deprecation (meta/runtime.yml
      # plugin_routing, amazon.aws 10.x): the bare spelling is how roles
      # write it (mateothegreat.aws_vpc_create, issue #865) - see
      # redirect_deprecation_lookup for why the bare qualification cannot
      # go through MODULE_SEARCH_COLLECTIONS.
      "amazon.aws.ec2_vpc_peer" => {warning_text: "ec2_vpc_peer has been renamed to ec2_vpc_peering. Please update your tasks.", collection: "amazon.aws", version: "13.0.0"},
      # community.digitalocean's meta/runtime.yml deprecates digital_ocean
      # with no redirect at all (removal_version 2.0.0), so real's console
      # line is the loader's own record_deprecation text for the resolved
      # FQCN. The collection is in neither MODULE_SEARCH_COLLECTIONS nor
      # AVAILABLE_PLUGINS - digital_ocean is not a krikri-supported module,
      # only its load-time warning is observable (jasonheecs.digitalocean's
      # "Register SSH key" task, issue #2253). The bare `digital_ocean:`
      # spelling reaches this entry through ansible_builtin_runtime.yml's
      # own redirect - see redirect_deprecation_lookup.
      "community.digitalocean.digital_ocean" => {warning_text: "see plugin documentation for details", collection: "community.digitalocean", version: "2.0.0"},
      # community.postgresql 4.2.0's meta/runtime.yml deprecates
      # postgresql_set in favor of postgresql_alter_system (removal 5.0.0);
      # the role writes the bare spelling, so the console line echoes the
      # resolved FQCN with a position-less Origin (issue #3009).
      "community.postgresql.postgresql_set" => {warning_text: "Use postgresql_alter_system instead.", collection: "community.postgresql", version: "5.0.0"},
      # ansible-core's own builtin-runtime deprecations for apt_repository
      # and apt_key (ansible_builtin_runtime.yml, removal_version "2.25",
      # warning_text "Use deb822_repository instead." - the console tail
      # names ansible-core, not a collection). Live-verified vs 2.19.11:
      # apt_repository's FQCN spelling echoes "ansible.builtin.apt_repository"
      # and its bare and ansible.legacy spellings echo the bare
      # "apt_repository" (the loader matches the builtin-runtime's bare key
      # for those), so the table carries explicit FQCN and bare entries and
      # the legacy spelling falls back to the bare key below. apt_key's
      # entries came from issue #917 and are unchanged here; note that a
      # 2.21.6 recheck of `ansible.legacy.apt_key:` prints the BARE
      # "apt_key" with a position-less Origin instead of that entry's
      # qualified echo, a divergence still open on its own issue.
      "ansible.builtin.apt_repository" => {warning_text: "Use deb822_repository instead.", collection: "ansible.builtin", version: "2.25"},
      "apt_repository"                 => {warning_text: "Use deb822_repository instead.", collection: "ansible.builtin", version: "2.25"},
      "apt_key"                        => {warning_text: "Use deb822_repository instead.", collection: "ansible.builtin", version: "2.25"},
      "ansible.builtin.apt_key"        => {warning_text: "Use deb822_repository instead.", collection: "ansible.builtin", version: "2.25"},
      "ansible.legacy.apt_key"         => {warning_text: "Use deb822_repository instead.", collection: "ansible.builtin", version: "2.25"},
    }

    # The table entry for a module name, together with the FQCN the
    # warning must carry: an as-written FQCN matches the table directly,
    # a bare (non-FQCN) spelling is qualified through
    # MODULE_SEARCH_COLLECTIONS - real's loader resolves the bare name
    # the same way before record_deprecation fires, so the console line
    # echoes the resolved FQCN, never the as-written spelling. The
    # qualification matters only for names krikri does not implement
    # natively (proxmox_kvm, mysql_replication/mysql_role):
    # task.module_name keeps the as-written
    # bare name when resolve_module_name comes up empty, so without it
    # the bare spelling would go unwarned; a supported module's bare
    # spelling already arrives here resolved.
    private def self.redirect_deprecation_lookup(name : String) : {String, NamedTuple(warning_text: String, collection: String, version: String)}?
      # The bare apt_key entry is keyed as-written (ansible-core 2.19.11
      # echoes "apt_key", not a resolved FQCN, for that spelling), so it must
      # win before the MODULE_SEARCH_COLLECTIONS qualification below would
      # resolve it onto ansible.builtin.apt_key.
      if entry = REDIRECT_DEPRECATIONS[name]?
        return {name, entry}
      end
      if name.includes?(".")
        # The ansible.legacy. collection resolves a task's name through the
        # builtin-runtime's bare key, so its console line echoes the BARE
        # name: live-verified vs ansible-core 2.21.6, `ansible.legacy.
        # apt_repository:` prints "apt_repository has been deprecated...",
        # never the as-written qualified spelling. Scoped to that prefix
        # because only it reads the builtin table bare - any other dotted
        # name reaching here resolved to nothing and warns not at all.
        if name.starts_with?("ansible.legacy.") && (bare = name.split(".").last?)
          if entry = REDIRECT_DEPRECATIONS[bare]?
            return {bare, entry}
          end
        end
        return nil
      end
      MODULE_SEARCH_COLLECTIONS.each do |collection|
        qualified = "#{collection}.#{name}"
        if entry = REDIRECT_DEPRECATIONS[qualified]?
          return {qualified, entry}
        end
      end
      # A bare name whose redirect CHAIN lands on a table entry warns with
      # the chain's end, exactly like real's loader (bare `digital_ocean:`
      # hops through ansible_builtin_runtime.yml onto
      # community.digitalocean.digital_ocean, whose own routing deprecates
      # it). The collection need not be in MODULE_SEARCH_COLLECTIONS for
      # this: community.digitalocean ships no krikri-supported module, so
      # only that load-time warning is observable (issue #2253).
      chain_end = CollectionIndex.module_redirect_chain(name)
      if chain_end != name
        if entry = REDIRECT_DEPRECATIONS[chain_end]?
          return {chain_end, entry}
        end
      end
      # amazon.aws is deliberately not in MODULE_SEARCH_COLLECTIONS (its
      # bare names resolve through AVAILABLE_PLUGINS' own short-name
      # entries instead - see that constant's comment), so a bare AWS
      # module name only reaches the deprecation table through this
      # explicit prefix (the mateothegreat.aws_vpc_create round, issue
      # #865: real's loader resolves the bare `ec2_vpc_peer:` spelling to
      # amazon.aws.ec2_vpc_peer and the console line echoes that FQCN).
      qualified = "amazon.aws.#{name}"
      if entry = REDIRECT_DEPRECATIONS[qualified]?
        return {qualified, entry}
      end
      nil
    end

    # The FQCN that one of the deprecations above echoes on the console,
    # nil for every name that is not one of them. A caller compares it
    # against the as-written spelling to tell whether real kept the YAML
    # tag on the name: an as-written FQCN keeps it (a positioned Origin
    # block), a bare or ansible.legacy spelling is rebuilt by joining the
    # collection onto the name and prints the position-less
    # `Origin: <unknown>` form instead (issue #973).
    def self.redirect_deprecation_fqcn(name : String) : String?
      if lookup = redirect_deprecation_lookup(name)
        lookup[0]
      end
    end

    # The exact console [DEPRECATION WARNING] text ansible-core
    # 2.19.11 prints for one of the deprecations above (live-verified:
    # the loader's warning_text joined onto the "has been deprecated."
    # stem, followed by Display's removal-version tail naming the
    # collection and version). nil for every name that is not one of
    # the deprecations.
    def self.redirect_deprecation_text(name : String) : String?
      fqcn, entry = redirect_deprecation_lookup(name) || return nil
      # Display joins the loader's msg onto its removal tail through
      # join_sentences, which terminates an unpunctuated msg with a period
      # before the tail: community.digitalocean's warning_text is the bare
      # "see plugin documentation for details" (no period), and real still
      # prints "...for details. This feature will be removed...". The
      # result entry below keeps the loader's own unpunctuated msg, so this
      # normalization stays here.
      message = "#{fqcn} has been deprecated. #{entry[:warning_text]}"
      message += "." unless message.ends_with?('.') || message.ends_with?('!') || message.ends_with?('?')
      if entry[:collection] == "ansible.builtin"
        "#{message} This feature will be removed from ansible-core version #{entry[:version]}."
      else
        "#{message} This feature will be removed from collection '#{entry[:collection]}' version #{entry[:version]}."
      end
    end

    # The `deprecations` result entry real attaches to every executed
    # task result for a deprecated module (live-verified via register:
    # r.deprecations == [{"msg": "community.mysql.mysql_info has been
    # deprecated. Use ansible.mysql.mysql_info instead.",
    # "collection_name": "community.mysql", "version": "6.0.0",
    # "deprecator": {"resolved_name": "community.mysql", "type": null}}]
    # - note the msg carries NO removal tail; only the console line
    # does). nil for every name that is not one of the deprecations.
    def self.redirect_deprecation_result_entry(name : String) : JSON::Any?
      fqcn, entry = redirect_deprecation_lookup(name) || return nil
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
    # block: only the two builtin-core deprecations do (issues #917/#918 -
    # their console warning prints once per task occurrence, positioned at
    # the module key for the bare and FQCN spellings and position-less
    # `<unknown>` for ansible.legacy.); every collection-redirect entry
    # above is Origin-less and dedups per run. Matched on the bare trailing
    # segment because the table is keyed by bare and FQCN spellings alike.
    def self.origin_carrying_builtin_deprecation?(name : String) : Bool
      case name.split(".").last?
      when "apt_key", "apt_repository" then true
      else                                  false
      end
    end

    # ansible-core's own builtin-runtime tombstones for the three
    # pre-collection F5 module names - the exact console [ERROR] text
    # ansible-playbook 2.19.11 prints for them (live-verified for the
    # bare, ansible.builtin.- and ansible.legacy.-qualified spellings;
    # every spelling's message names the ansible.builtin FQCN, since
    # real resolves the bare name into ansible.builtin's routing before
    # the tombstone fires).
    BIGIP_ASM_POLICY_REMOVAL_MESSAGE = "The 'ansible.builtin.bigip_asm_policy' module has been removed. " \
                                       "bigip_asm_policy has been removed please use bigip_asm_policy_manage instead. " \
                                       "This feature was removed from ansible-core in a release after 2019-11-06."
    BIGIP_FACTS_REMOVAL_MESSAGE = "The 'ansible.builtin.bigip_facts' module has been removed. " \
                                  "bigip_facts has been removed please use bigip_device_info module. " \
                                  "This feature was removed from ansible-core in a release after 2019-11-06."
    BIGIP_GTM_FACTS_REMOVAL_MESSAGE = "The 'ansible.builtin.bigip_gtm_facts' module has been removed. " \
                                      "bigip_gtm_facts has been removed please use bigip_device_info module. " \
                                      "This feature was removed from ansible-core in a release after 2019-11-06."

    # Bare module names ansible-core can no longer resolve in ANY
    # collection (removed from ansible-core years ago and from the
    # collections that absorbed them), so every ansible-playbook
    # install hard-stops on them. Deliberately minimal: an entry here
    # hard-stops the whole run at parse time, so a name belongs here
    # only when it is unresolvable on EVERY real controller - never a
    # module that a current collection still ships. Widening = adding
    # entries here. Value is Ansible's own hard-stop error text for
    # that name: nil means the generic couldn't-resolve wording (what
    # ansible-core prints when nothing anywhere resolves the name),
    # while some removed names have Ansible print its own specific
    # removal message instead - verified live against ansible-core
    # 2.19.11, including which names get which wording.
    REMOVED_MODULE_TOMBSTONES = {
      "ec2_remote_facts"                 => nil,
      "ansible.builtin.ec2_remote_facts" => nil,
      "ansible.legacy.ec2_remote_facts"  => nil,
      "amazon.aws.ec2_remote_facts"      => nil,
      # ec2_ami_find was removed from ansible-core in 2.9 (renamed to
      # ec2_ami_info) and NEVER migrated into amazon.aws or community.aws,
      # and no collection's runtime routing names it - so every current
      # controller refuses the whole playbook at load with the generic
      # couldn't-resolve wording, rc=4. CivicActions.ec2-800-53-deploy
      # (round 29920530, issue #1665) lists it as the role's FIRST task,
      # ahead of a bare `include:`; while it was not tombstoned this engine
      # ran past it and stopped on the later removed action instead,
      # reporting a different message, Origin and exit code (1 vs real's 4).
      "ec2_ami_find"                 => nil,
      "ansible.builtin.ec2_ami_find" => nil,
      "ansible.legacy.ec2_ami_find"  => nil,
      # ec2_vpc was ansible-core's own VPC module in the pre-collections
      # era, and it was dropped rather than migrated: amazon.aws shipped the
      # split ec2_vpc_net/ec2_vpc_subnet/... modules instead. No current
      # release of amazon.aws or community.aws ships an ec2_vpc module file
      # or a routing entry naming it (checked against amazon.aws 12.1.0 and
      # community.aws 12.0.0), and ansible_builtin_runtime.yml has no
      # redirect for it either - so every controller refuses the whole
      # playbook at load with the generic couldn't-resolve wording, rc=4,
      # for all five spellings (probed real 2.21.6: each names the
      # AS-WRITTEN spelling). barraponto.aws-vpc (round 29928201, issue
      # #1842) writes the bare name as the role's FIRST task; while it was
      # not tombstoned this engine ran on, templated the task name and args,
      # and failed at run time with "Finalization of task args ... failed" -
      # a PLAY RECAP and rc=2 where real never starts the run.
      "ec2_vpc"                 => nil,
      "ansible.builtin.ec2_vpc" => nil,
      "ansible.legacy.ec2_vpc"  => nil,
      "amazon.aws.ec2_vpc"      => nil,
      "community.aws.ec2_vpc"   => nil,
      # community.aws deprecated ec2_elb_facts in 2.0.0 with
      # removal_version 3.0.0 and ships no module or routing entry for
      # it since, while ansible_builtin_runtime.yml still redirects the
      # bare name onto community.aws.ec2_elb_facts - a target no current
      # collection defines, so real refuses the whole playbook at load
      # with the generic couldn't-resolve wording, rc=4 (probed real
      # 2.21.6: bare, ansible.builtin.-, ansible.legacy.- and
      # community.aws.-qualified spellings all name the AS-WRITTEN
      # spelling). Aplyca.deployab (round 29918091, issue #1592) lists
      # it at "Get ELB facts" ahead of the role's own ec2_remote_facts
      # task; while only the latter was tombstoned this engine ran on
      # and refused at the LATER task, reporting a different name and
      # Origin than real's first unresolvable task.
      "ec2_elb_facts"                 => nil,
      "ansible.builtin.ec2_elb_facts" => nil,
      "ansible.legacy.ec2_elb_facts"  => nil,
      "community.aws.ec2_elb_facts"   => nil,
      # facts was setup's alias through ansible-core 2.20 (a facts.py
      # wrapper next to setup.py) and 2.21 removed it with no redirect:
      # every 2.21.6 controller refuses the whole playbook at load with
      # the generic couldn't-resolve wording, rc=4, no PLAY output, for
      # all three spellings (probed live vs 2.21.6 - the message names
      # the AS-WRITTEN spelling). The AVAILABLE_PLUGINS entry and the
      # plugins/facts.cr binary stay: the engine's own gather path runs
      # that binary directly (PluginManager/executor_facts_register), and
      # this tombstone is what refuses the NAME at parse time, consulted
      # ahead of resolution (issue #3116: a `facts:` task ran here and
      # exited 0 where real aborts with rc=4).
      "facts"                 => nil,
      "ansible.builtin.facts" => nil,
      "ansible.legacy.facts"  => nil,
      # Removed from community.general in v10.0.0 (its own runtime.yml
      # tombstones the FQCN), so every controller on a current
      # collection hard-fails on it (idealista.consul-role, round 033).
      # Both spellings: a task can reference it bare when `collections:`
      # is set on the play (or historically, before FQCNs were the
      # convention) - the FQCN spelling got its own tombstone message
      # from the collection reference data below; the bare spelling
      # stays on the generic-refusal nil entry here.
      "consul_acl" => nil,
      # Removed from community.general in v2.0.0 (superseded by
      # `docker_compose`), so every controller on a current collection
      # hard-fails on it. krzysztof-magosa.docker (round 180) and
      # inhumantsar.docker-compose-gitlab (issue #8) write the BARE name
      # (`docker_service:`, no FQCN): real resolves the bare spelling
      # through ansible_builtin_runtime.yml's redirect onto
      # community.general.docker_service and then hits that collection's
      # own meta/runtime.yml tombstone, so the load refuses with the
      # FQCN's removal message and rc=1 - NOT the generic couldn't-
      # resolve rc=4 (live-verified vs 2.19.11 for the bare,
      # ansible.builtin.- and ansible.legacy.-qualified spellings). The
      # bare spelling keeps its nil entry here as the fallback for
      # controllers WITHOUT community.general installed, where real's
      # redirect chain dies at the collection import and the name falls
      # back to the generic couldn't-resolve refusal; with the
      # collection present, raise_unresolvable_module_error's
      # redirect-target hop supplies the FQCN message from the
      # collection reference data below.
      "docker_service" => nil,
      # ansible-core's own builtin-runtime module tombstones (the
      # plugin_routing.modules.<name>.tombstone entries in
      # ansible_builtin_runtime.yml - the same table the `include:`
      # action tombstone comes from): the three pre-collection F5
      # module names ansible-core itself tombstoned (removal_date
      # 2019-11-06). These refuse on EVERY controller unconditionally -
      # the tombstone lives in ansible.builtin's own routing data, no
      # collection install involved - with rc=1 and the live-verified
      # (vs 2.19.11, all three spellings) message built from the
      # loader's "The '<fqcn>' module has been removed." wrapper plus
      # the table's warning_text plus the removal-date tail.
      # (f5_utils's tombstone entry is plugin_routing.module_utils -
      # not a module tombstone - so a bare `f5_utils:` stays on the
      # generic couldn't-resolve rc=4, also live-verified.)
      "bigip_asm_policy"                 => BIGIP_ASM_POLICY_REMOVAL_MESSAGE,
      "ansible.builtin.bigip_asm_policy" => BIGIP_ASM_POLICY_REMOVAL_MESSAGE,
      "ansible.legacy.bigip_asm_policy"  => BIGIP_ASM_POLICY_REMOVAL_MESSAGE,
      "bigip_facts"                      => BIGIP_FACTS_REMOVAL_MESSAGE,
      "ansible.builtin.bigip_facts"      => BIGIP_FACTS_REMOVAL_MESSAGE,
      "ansible.legacy.bigip_facts"       => BIGIP_FACTS_REMOVAL_MESSAGE,
      "bigip_gtm_facts"                  => BIGIP_GTM_FACTS_REMOVAL_MESSAGE,
      "ansible.builtin.bigip_gtm_facts"  => BIGIP_GTM_FACTS_REMOVAL_MESSAGE,
      "ansible.legacy.bigip_gtm_facts"   => BIGIP_GTM_FACTS_REMOVAL_MESSAGE,
      # docker_compose (the compose v1 module) - community.docker
      # removed it in v4.0.0 (docker-compose v1 is End-of-Life since
      # July 2022; community.docker.docker_compose_v2 is the
      # replacement) and community.general's own redirect now lands on
      # that tombstone, so every current controller hard-stops. The
      # message is the collection's own removal text, NOT the generic
      # couldn't-resolve wording, and it names the RESOLVED
      # community.docker.docker_compose spelling, never the as-written
      # one - identical for all three spellings (bare,
      # community.general.- and community.docker.-qualified; verified
      # live against ansible-core 2.19.11 with a minimal repro).
      # lucasmaurice.awx (round 900444) writes the bare name; this
      # engine previously fell through to the unavailable-module path
      # and failed at RUN time with a misleading "docker: No such file
      # or directory" instead of matching Ansible's own
      # removed-module hard stop. docker_compose_v2 itself is a
      # separate, fully-implemented plugin (plugins/docker_compose_v2.cr)
      # - this tombstones only the removed v1 module.
      "community.docker.docker_compose"  => DOCKER_COMPOSE_REMOVAL_MESSAGE,
      "community.general.docker_compose" => DOCKER_COMPOSE_REMOVAL_MESSAGE,
      "docker_compose"                   => DOCKER_COMPOSE_REMOVAL_MESSAGE,
      # Tombstoned-removed MODULE FQCNs and their own load-time refusal
      # text, from each collection's meta/runtime.yml
      # plugin_routing.<leaf>.tombstone (removal_version +
      # warning_text equivalent) - probed against ansible-core
      # 2.19.11 by krikri-role-tester's orchestrator and stored in the
      # reference data at .tombstones_ref.json. Real refuses the WHOLE
      # playbook at load time for one of these: rc=1, zero tasks run,
      # even behind `when: false`, with "[ERROR]: <msg>" plus the
      # offending task's Origin block on stderr. The messages are each
      # entry's collection removal text byte-identical (all 159 are
      # type =="modules"; the data has zero type =="action" entries -
      # real's action-plugin tombstones beyond ansible.builtin.include's
      # do not appear in the explored data, and ansible.builtin.include
      # itself is refused upstream of this table, see RemovedActionError).
      # community.docker.docker_compose above stays byte-identical.
      # Bare/ansible.builtin./ansible.legacy. spellings are NOT added: a
      # bare spelling resolved to the tombstoned FQCN still hard-stops,
      # because the check consults the RESOLVED name too (see
      # raise_unresolvable_module_error's resolved: parameter).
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
      # kubernetes.core 2.0.0 tombstoned k8s_facts in favor of k8s_info
      # (its meta/runtime.yml plugin_routing.modules tombstone; live
      # probed - afonsog.k8s_jenkins, issue #847, writes the BARE name).
      # Real resolves the bare spelling through ansible_builtin_runtime.yml's
      # redirect onto kubernetes.core.k8s_facts and refuses with THIS
      # message and rc=1; a controller without the collection installed
      # falls back to the generic couldn't-resolve rc=4, which the bare
      # spelling's absence here leaves untouched (same split as
      # docker_service above).
      "kubernetes.core.k8s_facts" => "The 'kubernetes.core.k8s_facts' module has been removed. Use kubernetes.core.k8s_info instead. This feature was removed from collection 'kubernetes.core' version 2.0.0.",
      # kubernetes.core 0.1.0 also tombstoned k8s_raw (its meta/runtime.yml,
      # removal_version 0.1.0). jiri_kremser.spark_operator writes the BARE
      # `k8s_raw:` name (round 29934570, issue #2112), which real resolves
      # through ansible_builtin_runtime.yml's redirect onto this FQCN and
      # then refuses the whole playbook at load: rc=1, zero tasks run, this
      # message plus the task's Origin. While it was not tombstoned this
      # engine ran on, failed the role's earlier pip task and reported a
      # different message, Origin and exit code (2 vs real's 1).
      "kubernetes.core.k8s_raw" => "The 'kubernetes.core.k8s_raw' module has been removed. The k8s_raw module was slated for deprecation in Ansible 2.10 and has been removed. Use kubernetes.core.k8s instead. This feature was removed from collection 'kubernetes.core' version 0.1.0.",
    }
  end
end
