module Krikri
  module PluginHelpers
    # The one spelling of the RPM-family "load every enabled repo's
    # metadata" command (`makecache`), shared by every plugin that needs
    # it: `plugins/dnf.cr`, `plugins/yum.cr` and `plugins/dnf5.cr` through
    # RpmPackage, and `plugins/package.cr` through its own dnf/yum
    # backend.
    #
    # `-y` is not decoration. Ansible's dnf module drives libdnf
    # in-process, and that API imports a repo's `gpgkey=` (the key a
    # `repo_gpgcheck: true` repo verifies its repomd.xml against) without
    # asking anyone. The CLI asks first - "Importing GPG key 0x...: ...
    # Is this ok [y/N]:" - and a plugin run has no tty, so dnf reads EOF,
    # drops the import and then fails the metadata download with
    # "Failed to download metadata for repo 'X': repomd.xml GPG signature
    # verification error: Bad GPG signature". Ansible never reports that
    # failure: it imported the key silently and went on to its own
    # verdict. `-y` is the CLI's "yes", the same answer the API gives
    # (dgibbs64.netdata: the "Update dnf cache" handler reached through an
    # empty-names `update_cache:` task, and the `package:` removal whose
    # fill_sack probe loads the same metadata, both failed on it where
    # ansible-playbook was ok - issue #2307; live-verified on rockylinux:9
    # with dnf 4.14, where `dnf makecache` prompts and fails but
    # `dnf -y makecache` imports the key and succeeds).
    module RepoCacheRefresh
      # Order matters for dnf5, whose main options must precede the
      # command; dnf4 accepts `-y` in either position.
      def repo_cache_refresh_command(manager : String) : String
        "#{manager} -y makecache"
      end

      # The probe for callers that have not detected the host's manager
      # yet (the generic `package:` module, which may be on an apt host and
      # then never runs this at all).
      def rpm_family_repo_cache_refresh_command : String
        "#{repo_cache_refresh_command("dnf")} || #{repo_cache_refresh_command("yum")}"
      end
    end
  end
end
