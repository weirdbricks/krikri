module Krikri
  module PluginHelpers
    # Ansible's dnf module builds its dnf Base and fill_sack()s EVERY
    # enabled repo before it resolves anything at all, so a repo whose
    # repomd.xml cannot be downloaded fails the task with libdnf's bare
    # metadata msg whatever the request was - state: absent, a nameless
    # invocation, `list:`, an already-satisfied install, in --check too -
    # and never reaches its own per-request verdicts. This engine forms
    # many of those verdicts from probes that do not model that load (rpm
    # -q reads the database, a check-mode resolve that would come out
    # empty never runs at all), so the verdicts came out ok/per-spec where
    # ansible failed on the metadata (issue #1031, aaditya2801.k8s_master's
    # `package:` loop under --check; issue #2474, the same shape for a
    # URL/file spec whose header NEVRA is already installed).
    #
    # The probe is that metadata load and nothing more: an expiry-honouring
    # load (RepoCacheRefresh#repo_metadata_load_command), never a forced
    # refresh - fill_sack answers from a current cache, so a momentarily
    # unreachable mirror only fails the task once the cache has actually
    # expired (issue #2393). Only its metadata verdict surfaces - a host
    # whose repos all load keeps every existing verdict and shape
    # unchanged. Memoized: one probe per plugin process (one task),
    # whatever the verdict sites ask.
    #
    # Two plugins need it and each has its own spelling of the command
    # (`repo_metadata_load_command(pkg_manager_binary)` in RpmPackage,
    # `rpm_family_repo_metadata_load_command` in `package:`'s dnf backend,
    # which has not detected the host's manager yet), so the command is
    # the one input. Shared here rather than copied so the parsed shape
    # cannot drift between them.
    module FillSackProbe
      @fill_sack_failure : PluginResult? = nil
      @fill_sack_probed = false

      private def fill_sack_probe(command : String) : PluginResult?
        return @fill_sack_failure if @fill_sack_probed
        @fill_sack_probed = true
        probe = remote_exec(command)
        msg = repo_metadata_failure_msg(probe[:stdout] + "\n" + probe[:stderr])
        @fill_sack_failure = msg ? repo_metadata_failure_result(msg) : nil
      end
    end
  end
end
