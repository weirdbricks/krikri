module Krikri
  module PluginHelpers
    # The two spellings of the RPM-family "load every enabled repo's
    # metadata" command, shared by every plugin that needs one:
    # `plugins/dnf.cr`, `plugins/yum.cr` and `plugins/dnf5.cr` through
    # RpmPackage, and `plugins/package.cr` through its own dnf/yum
    # backend. Which spelling a caller needs is decided by the ansible-side
    # API it mirrors, not by convenience:
    #
    # - `repo_cache_refresh_command` (`makecache`) is the FORCED refresh,
    #   ansible's `base.update_cache()`. A `update_cache: true` request
    #   re-downloads every enabled repo's repomd.xml whether or not the
    #   cache is still current.
    # - `repo_metadata_load_command` is the metadata LOAD ansible's dnf
    #   module does at `base.fill_sack()` time, which honours each repo's
    #   `metadata_expire`: with a current cache it resolves from the cache
    #   without touching the network, so an unreachable mirror only fails
    #   the task once the cache has actually expired.
    #
    # Asking for the forced refresh where the fill_sack load belongs is
    # issue #2393: on the warm pass of adfinis-sygroup.azure_linux_image
    # Rocky's baseos mirrorlist was momentarily unresolvable while the
    # metadata cache was still hours inside its expiry. Ansible's
    # `package: {state: absent}` filled its sack from that cache and
    # reported ok; this engine's `makecache` probe forced the download and
    # failed the task with "Failed to download metadata for repo 'baseos'".
    # Live-verified on rockylinux:9 with dnf 4.14 in exactly that state:
    # `dnf -y makecache` fails, `dnf -y repoquery --whatprovides
    # /krikri-metadata-probe` exits 0, and both fail once the metadata has
    # expired or the repo was never cached at all (issue #1031's dead-repo
    # failure, which this must keep reporting).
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
      # The path the metadata-load probe asks about: nothing on any host
      # provides it, so the query resolves to zero rows and only the
      # metadata load itself can fail.
      METADATA_PROBE_PATH = "/krikri-metadata-probe"

      # Order matters for dnf5, whose main options must precede the
      # command; dnf4 accepts `-y` in either position.
      def repo_cache_refresh_command(manager : String) : String
        "#{manager} -y makecache"
      end

      # dnf5 keeps the refresh: on dnf 5.4 either command contacts an
      # expired-looking repo and `makecache` is the more forgiving of the
      # two, and dnf5's own metadata wording ("Failed to download metadata
      # (baseurl: ...) for repository ...") is not the dnf4 text the
      # callers parse, so switching it would change nothing they can see.
      def repo_metadata_load_command(manager : String) : String
        case manager
        when "dnf", "yum"
          "#{manager} -y repoquery --whatprovides #{METADATA_PROBE_PATH}"
        else
          repo_cache_refresh_command(manager)
        end
      end

      # The probe for callers that have not detected the host's manager
      # yet (the generic `package:` module, which may be on an apt host and
      # then never runs this at all).
      def rpm_family_repo_cache_refresh_command : String
        "#{repo_cache_refresh_command("dnf")} || #{repo_cache_refresh_command("yum")}"
      end

      def rpm_family_repo_metadata_load_command : String
        "#{repo_metadata_load_command("dnf")} || #{repo_metadata_load_command("yum")}"
      end
    end
  end
end
