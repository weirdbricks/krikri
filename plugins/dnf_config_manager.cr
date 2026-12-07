#!/usr/bin/env crystal
# community.general.dnf_config_manager - full port (issue #2424).
#
# cmusei.fixbuf's "Ensure the crb repository is enabled on rockylinux &
# alma" (cmusei.silk on rocky) is a community.general.dnf_config_manager
# task. krikri had no plugin for the module, so the task took the
# unavailable-module skip (`skipping:`, "uses unimplemented plugin" line,
# engine-limit exit 4) while real enabled crb - and because crb is the repo
# that carries doxygen, libpcap-devel and swig, the role's very next
# `package:` task then failed under krikri with "No package doxygen
# available." and every later block diverged too.
#
# Ported here in full: the module only ever drives /usr/bin/dnf through
# run_command (no python-dnf bindings), so nothing about it is unreachable
# on the RHEL-family targets this engine supports - main()'s hard-coded
# os.path.exists("/usr/bin/dnf") check, the `dnf repolist --all --verbose`
# read, and `dnf config-manager --assumeyes --set-<state>`.
require "json"
require "../src/krikri/base_plugin"
require "../src/krikri/plugin_helpers/ansible_arg_validation"
require "../src/krikri/plugin_helpers/dnf_config_manager"
require "../src/krikri/plugin_helpers/run_command_failure"

module Krikri
  class DnfConfigManagerPlugin < BasePlugin
    include PluginHelpers::AnsibleArgValidation

    # main()'s argument_spec, name => aliases, in declaration order.
    SPEC = {
      "name"  => %w[],
      "state" => %w[],
    }

    STATE_CHOICES = %w[enabled disabled]

    alias Dnf = PluginHelpers::DnfConfigManager

    # A dnf invocation that ran and exited non-zero (run_command's
    # check_rc=True), or one that could not be executed at all.
    class CommandFailed < Exception
      getter args : Array(String)
      getter rc : Int32?
      getter stdout : String
      getter stderr : String

      def initialize(@args : Array(String), @rc : Int32?, @stdout : String, @stderr : String, detail : String)
        super(detail)
      end
    end

    def execute : PluginResult
      if error = validate_arguments
        return error
      end

      # main(): the hard-coded path check comes before ANY dnf invocation,
      # check mode included.
      unless File.exists?(Dnf::DNF_BIN)
        return PluginResult.new(changed: false, failed: true, msg: "#{Dnf::DNF_BIN} was not found")
      end

      configure_repositories
    rescue error : CommandFailed
      command_failure(error)
    rescue error : Dnf::ParseError
      PluginResult.new(changed: false, failed: true, msg: error.message || "")
    end

    # AnsibleModule construction: the values/choices checks in spec order,
    # the unsupported-parameter error last (real appends UnsupportedError
    # after every other check and surfaces only errors[0]).
    private def validate_arguments : PluginResult?
      state = @params["state"]?
      if state && !STATE_CHOICES.includes?(state)
        return choices_error("state", STATE_CHOICES, state)
      end

      unsupported = unsupported_param_keys(@params, SPEC)
      unless unsupported.empty?
        return unsupported_params_error(invoked_module_name, unsupported, SPEC)
      end

      nil
    end

    # Real's AnsibleModule self._name is the task's own action string, so an
    # FQCN task's unsupported-parameters message quotes the FQCN while a
    # `collections:`-scoped bare `dnf_config_manager:` quotes the bare name.
    private def invoked_module_name : String
      @params["_ansible_action_name"]? || @params["_module_name"]? ||
        "community.general.dnf_config_manager"
    end

    # main()'s body after the binary check: read the current states, work
    # out which of the requested repos differ, and (outside check mode)
    # flip them, then re-read to prove it took. Check mode returns BEFORE
    # the post read, so repo_states_post is absent from that result - real
    # never inserts the key on that path.
    private def configure_repositories : PluginResult
      state = @params["state"]? || "enabled"
      pre = repo_states
      to_change = [] of String

      requested_names.each do |repo_id|
        unless pre.has_key?(repo_id)
          return PluginResult.new(changed: false, failed: true,
            msg: "did not find repo with ID '#{repo_id}' in dnf repolist --all --verbose")
        end
        to_change << repo_id unless pre[repo_id] == state
      end

      pre_packed = Dnf.pack_repo_states(pre)
      changed = !to_change.empty?

      if true?(@params["_ansible_check_mode"]?)
        return PluginResult.new(changed: changed, failed: false,
          repo_states_pre: pre_packed, changed_repos: to_change,
          key_order: %w[changed repo_states_pre changed_repos])
      end

      run_dnf(Dnf.set_state_args(to_change, state)) unless to_change.empty?

      post = repo_states
      to_change.each do |repo_id|
        unless post[repo_id]? == state
          # fail_json(msg=...) with no result dict: the controller backfills
          # changed: false, so the flipped repos and the pre/post reads do
          # NOT ride along with this failure.
          return PluginResult.new(changed: false, failed: true,
            msg: "dnf config-manager failed to make '#{repo_id}' #{state}")
        end
      end

      PluginResult.new(changed: changed, failed: false,
        repo_states_pre: pre_packed, changed_repos: to_change,
        repo_states_post: Dnf.pack_repo_states(post),
        key_order: %w[changed repo_states_pre changed_repos repo_states_post])
    end

    private def repo_states : Hash(String, String)
      Dnf.parse_repo_states(run_dnf(Dnf.repolist_args))
    end

    # check_type_list on the wire: a list arrives as JSON, a plain string is
    # comma-split (roles write `name: crb`), and nothing else converts.
    private def requested_names : Array(String)
      raw = @params["name"]?
      return [] of String unless raw

      parse_sub_list(raw).compact_map do |element|
        value = element.raw
        case value
        when String         then value
        when Int64, Float64 then value.to_s
        end
      end
    end

    # main() sets run_command_environ_update = {LANGUAGE: C, LC_ALL: C}, so
    # the repolist output this parses is never localized.
    private def run_dnf(args : Array(String)) : String
      stdout = IO::Memory.new
      stderr = IO::Memory.new
      status = begin
        Process.run(Dnf::DNF_BIN, args, output: stdout, error: stderr,
          env: {"LANGUAGE" => "C", "LC_ALL" => "C"})
      rescue error : File::NotFoundError | File::AccessDeniedError
        raise CommandFailed.new(args, nil, "", "", error.message || "")
      end

      unless status.success?
        raise CommandFailed.new(args, status.exit_code, stdout.to_s, stderr.to_s,
          stderr.to_s.rstrip)
      end
      stdout.to_s
    end

    # run_command(check_rc=True): msg is the sanitized stderr and the result
    # carries cmd/rc/stdout/stderr (plus their _lines splits).
    private def command_failure(error : CommandFailed) : PluginResult
      rc = error.rc
      return PluginHelpers::RunCommandFailure.not_found(Dnf::DNF_BIN, command_line(error)) if rc.nil?

      PluginHelpers::RunCommandFailure.nonzero_exit(command_line(error), rc,
        error.stdout, error.stderr)
    end

    private def command_line(error : CommandFailed) : String
      ([Dnf::DNF_BIN] + error.args).join(" ")
    end
  end
end

input = STDIN.gets_to_end
config = JSON.parse(input)
plugin = Krikri::DnfConfigManagerPlugin.new(config)
plugin.run
