module Krikri
  module PluginHelpers
    # community.general.dnf_config_manager's own python, ported as shared
    # code so the plugin and its specs agree on every wording (issue
    # #2424). The module is a thin wrapper around `/usr/bin/dnf` - no
    # python-dnf bindings - so what real does is: run `repolist --all
    # --verbose`, fold each `Repo-id`/`Repo-status` pair into a map, then
    # `config-manager --assumeyes --set-<state> <ids>` for the repos whose
    # state differs.
    module DnfConfigManager
      # main()'s DNF_BIN: a hard-coded path, NOT get_bin_path, so a host
      # with dnf installed somewhere else still fails real's own
      # `"/usr/bin/dnf was not found"`.
      DNF_BIN = "/usr/bin/dnf"

      # get_repo_states' two matchers, ported verbatim (re.match, so both
      # are anchored at the start of the line).
      REPO_ID_RE     = /^Repo-id\s*:\s*(\S+)$/
      REPO_STATUS_RE = /^Repo-status\s*:\s*(disabled|enabled)$/

      # The module's own two parse refusals (get_repo_states).
      class ParseError < Exception
      end

      # get_repo_states: repo id => "enabled"/"disabled", in the order dnf
      # printed them. A second Repo-id before its Repo-status, or a
      # Repo-status before any Repo-id, is dnf output the module refuses
      # rather than guesses at.
      def self.parse_repo_states(output : String) : Hash(String, String)
        repos = Hash(String, String).new
        last_repo = ""
        output.split('\n').each do |line|
          if match = REPO_ID_RE.match(line)
            unless last_repo.empty?
              raise ParseError.new("dnf repolist parse failure: parsed another repo id before next status")
            end
            last_repo = match[1]
            next
          end
          if match = REPO_STATUS_RE.match(line)
            raise ParseError.new("dnf repolist parse failure: parsed status before repo id") if last_repo.empty?
            repos[last_repo] = match[1]
            last_repo = ""
          end
        end
        repos
      end

      # pack_repo_states_for_return: the two lists, each sorted, so the
      # result does not depend on dnf's own printing order.
      def self.pack_repo_states(states : Hash(String, String)) : Hash(String, Array(String))
        enabled = [] of String
        disabled = [] of String
        states.each do |repo_id, state|
          (state == "enabled" ? enabled : disabled) << repo_id
        end
        enabled.sort!
        disabled.sort!
        {"enabled" => enabled, "disabled" => disabled}
      end

      # get_repo_states' run_command args.
      def self.repolist_args : Array(String)
        ["repolist", "--all", "--verbose"]
      end

      # set_repo_states' run_command args: one call for every repo that
      # needs it, never one call per repo.
      def self.set_state_args(repo_ids : Array(String), state : String) : Array(String)
        ["config-manager", "--assumeyes", "--set-#{state}"] + repo_ids
      end
    end
  end
end
