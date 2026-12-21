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

    # Spec-only seam (issue #3138): the module's DNF_BIN is an absolute,
    # non-PATH path, so a spec cannot shim it with a fake dnf on PATH.
    # Playbooks can never supply it - the controller-side argspec check
    # rejects it as an unsupported parameter before the plugin runs.
    DNF_BIN_PARAM = "_dnf_bin"

    alias Dnf = PluginHelpers::DnfConfigManager

    # A dnf invocation that ran and exited non-zero (run_command's
    # check_rc=True), or one that could not be executed at all.
    class CommandFailed < Exception
      getter args : Array(String)
      getter rc : Int32?
      getter stdout : String
      getter stderr : String
      # exec_errno is set for a spawn that never started (run_command's
      # OSError branch: rc=errno, no stdout/stderr), exception_detail for
      # the generic non-OSError exception branch (rc=257).
      getter exec_errno : Int32?
      getter exception_detail : String?

      def initialize(@args : Array(String), @rc : Int32?, @stdout : String, @stderr : String,
                     @exec_errno : Int32? = nil, @exception_detail : String? = nil)
        super(@exception_detail || "dnf invocation failed")
      end
    end

    def execute : PluginResult
      if error = validate_arguments
        return error
      end

      # main(): the hard-coded path check comes before ANY dnf invocation,
      # check mode included.
      unless File.exists?(dnf_bin)
        return PluginResult.new(changed: false, failed: true, msg: "#{dnf_bin} was not found")
      end

      configure_repositories
    rescue error : CommandFailed
      command_failure(error)
    rescue error : Dnf::ParseError
      PluginResult.new(changed: false, failed: true, msg: error.message || "")
    end

    private def dnf_bin : String
      @params[DNF_BIN_PARAM]? || Dnf::DNF_BIN
    end

    # AnsibleModule construction: the types checks in spec order, then the
    # choices check, then the unsupported-parameter error last (real appends
    # UnsupportedError after every other check and surfaces only errors[0]).
    private def validate_arguments : PluginResult?
      if failure = name_type_failure
        return failure
      end

      if @params.has_key?("state")
        state = python_str_param("state")
        return choices_error("state", STATE_CHOICES, state) unless STATE_CHOICES.includes?(state)
      end

      checked = @params.reject { |key, _| key == DNF_BIN_PARAM }
      unsupported = unsupported_param_keys(checked, SPEC)
      unless unsupported.empty?
        return unsupported_params_error(invoked_module_name, unsupported, SPEC)
      end

      nil
    end

    # check_type_list: only a dict and an explicit None are rejected for
    # name (a string comma-splits, int/float/bool become a one-element
    # list, a list keeps its members). elements=str's check_type_str
    # converts every element without raising.
    private def name_type_failure : PluginResult?
      return nil unless @params.has_key?("name")
      if explicit_null_param?("name")
        return none_list_error
      end

      if native = non_string_param("name")
        case native.raw
        when Nil
          return none_list_error
        when Hash
          return PluginResult.new(changed: false, failed: true,
            msg: "argument 'name' is of type dict and we were unable to convert to list: " \
                 "<class 'dict'> cannot be converted to a list")
        end
      end

      nil
    end

    private def none_list_error : PluginResult
      PluginResult.new(changed: false, failed: true,
        msg: "argument 'name' is of type NoneType and we were unable to convert to list: " \
             "<class 'NoneType'> cannot be converted to a list")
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
      state = @params.has_key?("state") ? python_str_param("state") : "enabled"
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
        # Real indexes repo_states_post[repo_id] directly, so a repo that
        # vanished from the listing crashes the module with KeyError's
        # message (the key's repr) instead of the graceful failure below.
        unless post.has_key?(repo_id)
          return PluginResult.module_crash(python_repr_string(repo_id), include_detail: false)
        end
        unless post[repo_id] == state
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

    # check_type_list + elements=str over the param wire:
    #   * a native list keeps its members (converted with check_type_str);
    #   * a native scalar becomes a one-element list;
    #   * a plain string is comma-split with no trimming, and "" is ONE
    #     empty element (Python "".split(",") == [""]);
    #   * native null/dict were already rejected by name_type_failure.
    private def requested_names : Array(String)
      return [] of String unless @params.has_key?("name")
      return [] of String if explicit_null_param?("name")

      if native = non_string_param("name")
        case raw = native.raw
        when Array(JSON::Any)
          return raw.map { |element| check_type_str(element) }
        when String
          return raw.split(",")
        when Hash, Nil
          return [] of String
        else
          return [check_type_str(native)]
        end
      end

      (@params["name"]? || "").split(",")
    end

    # check_type_str: None -> "", bools via Python str(), containers via
    # Python repr(), numbers via Python str().
    private def check_type_str(value : JSON::Any) : String
      case raw = value.raw
      when Nil          then ""
      when String       then raw
      when Bool         then raw ? "True" : "False"
      when Int64, Int32 then raw.to_s
      when Float64      then python_float_str(raw)
      when Array, Hash  then python_repr(value)
      else                   raw.to_s
      end
    end

    private def python_str_param(key : String) : String
      if @params.has_key?(key) && explicit_null_param?(key)
        return ""
      end
      if native = non_string_param(key)
        return check_type_str(native)
      end
      @params[key]? || ""
    end

    private def python_repr(value : JSON::Any) : String
      case raw = value.raw
      when Hash(String, JSON::Any)
        "{#{raw.map { |key, item| "#{python_repr_string(key)}: #{python_repr(item)}" }.join(", ")}}"
      when Array(JSON::Any)
        "[" + raw.map { |item| python_repr(item) }.join(", ") + "]"
      when Nil
        "None"
      when Bool
        raw ? "True" : "False"
      when Int64, Int32
        raw.to_s
      when Float64
        python_float_str(raw)
      else
        python_repr_string(raw.as(String))
      end
    end

    private def python_repr_string(raw : String) : String
      quote = raw.includes?('\'') && !raw.includes?('"') ? '"' : '\''
      escaped = String.build do |io|
        raw.each_char do |char|
          case char
          when '\\'  then io << "\\\\"
          when '\n'  then io << "\\n"
          when '\r'  then io << "\\r"
          when '\t'  then io << "\\t"
          when quote then io << '\\' << char
          else
            if char.ord < 0x20 || char.ord == 0x7f
              io << "\\x" << char.ord.to_s(16).rjust(2, '0')
            else
              io << char
            end
          end
        end
      end
      "#{quote}#{escaped}#{quote}"
    end

    # Python's str()/repr() of a float: plain decimal in [1e15, 1e16), the
    # exponent form carries a sign and at least two digits.
    private def python_float_str(value : Float64) : String
      return "nan" if value.nan?
      return (value > 0 ? "inf" : "-inf") if value.infinite?
      return "-0.0" if value.zero? && (1.0 / value) < 0
      if value == value.trunc && value.abs < 1e16
        "#{value.trunc.to_i64}.0"
      else
        text = value.to_s
        if e_pos = text.index('e')
          mantissa = text[0...e_pos].sub(/\.0\z/, "").sub(/\.\z/, "")
          exponent = text[(e_pos + 1)..]
          sign = exponent.starts_with?('-') ? "-" : "+"
          digits = exponent.lstrip("+-").rjust(2, '0')
          "#{mantissa}e#{sign}#{digits}"
        else
          text
        end
      end
    end

    # main() sets run_command_environ_update = {LANGUAGE: C, LC_ALL: C}, so
    # the repolist output this parses is never localized.
    private def run_dnf(args : Array(String)) : String
      # run_command expands ~ and $VARS in every argv token before Popen.
      expanded_args = args.map { |arg| expand_tilde(expand_dollar_vars(arg)) }
      binary = dnf_bin
      if check = PluginHelpers::RunCommandFailure.exec_check(binary)
        errno, _reason = check
        raise CommandFailed.new(expanded_args, nil, "", "", errno)
      end

      stdout = IO::Memory.new
      stderr = IO::Memory.new
      status = begin
        Process.run(binary, expanded_args, output: stdout, error: stderr,
          env: {"LANGUAGE" => "C", "LC_ALL" => "C"})
      rescue File::NotFoundError
        raise CommandFailed.new(expanded_args, nil, "", "", 2)
      rescue File::AccessDeniedError
        raise CommandFailed.new(expanded_args, nil, "", "", 13)
      rescue error : File::Error
        raise CommandFailed.new(expanded_args, nil, "", "",
          PluginHelpers::RunCommandFailure::GENERIC_FAILURE_ERRNO, error.message || "Error executing command.")
      end

      unless status.success?
        raise CommandFailed.new(expanded_args, status.exit_code, stdout.to_s, stderr.to_s)
      end
      stdout.to_s
    end

    # run_command(check_rc=True): msg is the sanitized stderr and the result
    # carries cmd/rc/stdout/stderr (plus their _lines splits). A spawn that
    # never started carries run_command's OSError shape (rc=errno).
    private def command_failure(error : CommandFailed) : PluginResult
      cmd = PluginHelpers::RunCommandFailure.clean_args([dnf_bin] + error.args)
      if rc = error.rc
        return PluginHelpers::RunCommandFailure.nonzero_exit(cmd, rc, error.stdout, error.stderr)
      end

      errno = error.exec_errno || 2
      if errno == PluginHelpers::RunCommandFailure::GENERIC_FAILURE_ERRNO
        return PluginHelpers::RunCommandFailure.generic_failure(
          error.exception_detail || "Error executing command.", cmd)
      end
      PluginHelpers::RunCommandFailure.exec_failure(dnf_bin, errno, cmd)
    end
  end
end

input = STDIN.gets_to_end
config = JSON.parse(input)
plugin = Krikri::DnfConfigManagerPlugin.new(config)
plugin.run
