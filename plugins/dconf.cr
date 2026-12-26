#!/usr/bin/env crystal
# community.general.dconf - native port (issue #2391).
#
# ccdc.build_machine_desktop_environment's "Disable idle screen lock" loop
# was dropped as "uses unimplemented plugin: community.general.dconf" (every
# item `skipping:`, then the engine-limit exit 4) where real Ansible ran the
# module and answered changed/ok per dconf's own database - so the role's
# --check block compared ansible's `ok=14 skipped=4 exit 0` against krikri's
# `ok=13 skipped=5 exit 4`.
#
# Ported from community.general 12.5.0's dconf.py: the argspec, the three
# states (present/absent/read), the GLib GVariant-aware equality its write()
# and reset() decide `changed` with (see PluginHelpers::GVariant), and the
# D-Bus wrapper every mutation runs under (dbus-run-session unless the user
# already has a usable session bus).
# NOT ported: the module's gi/psutil import probes and the "using string
# comparison" deprecation they emit when gi is missing - warning-tier text
# that never changes a task's own result (and the CI image lacks both
# Python libraries, so probing them would turn every replay into a false
# missing-library failure).
require "json"
require "../src/krikri/base_plugin"
require "../src/krikri/plugin_helpers/ansible_arg_validation"
require "../src/krikri/plugin_helpers/gvariant"

module Krikri
  class DconfPlugin < BasePlugin
    include PluginHelpers::AnsibleArgValidation

    STATE_CHOICES = %w[present absent read]

    # Real 12.5.0 argument_spec insertion order (key/state/value sorted by
    # the Unsupported-parameters wording).
    SPEC = {
      "state" => [] of String,
      "key"   => [] of String,
      "value" => [] of String,
    }

    # Raised for an uncaught Python exception in the module (only the
    # None-value TypeError GLib raises inside Variant.parse). AnsibleModule's
    # crash wrapper reports it with the exception's str().
    class DconfCrash < Exception
    end

    def execute : PluginResult # ameba:disable Metrics/CyclomaticComplexity
      state = @params["state"]? || "present"

      unless @params.has_key?("key")
        return missing_required_error(["key"])
      end

      unless STATE_CHOICES.includes?(state)
        return PluginResult.new(changed: false, failed: true,
          msg: "value of state must be one of: #{STATE_CHOICES.join(", ")}, got: #{state}")
      end

      # required_if is a KEY-presence check in Ansible's validation
      # (validation.py check_required_if -> count_terms), so an explicit
      # `value: null` satisfies `state: present` just like a real value.
      if state == "present" && !@params.has_key?("value")
        return PluginResult.new(changed: false, failed: true,
          msg: "state is present but all of the following are missing: value")
      end

      if unsupported = unsupported_param_keys(@params, SPEC)
        unless unsupported.empty?
          return unsupported_params_error("community.general.dconf", unsupported, SPEC)
        end
      end

      key = @params["key"]
      check_mode = true?(@params["_ansible_check_mode"]?)

      dconf_bin = find_required_binary("dconf")
      unless dconf_bin
        return PluginResult.new(changed: false, failed: true, msg: missing_executable_message("dconf"))
      end

      case state
      when "read"
        read_state(dconf_bin, key)
      when "present"
        write_value(dconf_bin, key, desired_value_text, check_mode)
      else
        reset_value(dconf_bin, key, check_mode)
      end
    rescue ex : DconfCrash
      PluginResult.module_crash(ex.message || "dconf module error")
    end

    private def read_state(bin : String, key : String) : PluginResult
      current, failure = read_current(bin, key)
      return failure if failure
      PluginResult.new(changed: false, failed: false,
        value: current ? JSON::Any.new(current) : JSON::Any.new(nil))
    end

    # main()'s value coercion: a boolean param becomes dconf's own
    # `true`/`false` spelling, anything else Python's str(). A role's
    # `value: 0` reaches the module as the YAML int and is written as "0",
    # and a list/dict param as its Python str() (`['a', 'b']`, `{'a': 1}`).
    # The parser preserves a native container list/dict on the wire (see
    # the dconf entry in
    # playbook_parser/module_params.cr) so an all-string list is not
    # confused with a plain comma-joined string.
    private def desired_value_text : String?
      return nil if explicit_null_param?("value")
      if native = non_string_param("value")
        case native.raw
        when Bool
          return native.as_bool ? "true" : "false"
        when String
          return native.as_s
        else
          return python_repr(native)
        end
      end
      if members = non_string_member_list("value")
        return python_repr(JSON::Any.new(members))
      end
      @params["value"]?
    end

    # Python's repr() of a value, which is what str() yields for the
    # non-scalar types a dconf value can be written as.
    private def python_repr(value : JSON::Any) : String
      case raw = value.raw
      when String
        python_string_repr(value.as_s)
      when Bool
        raw ? "True" : "False"
      when Nil
        "None"
      when Array
        "[" + value.as_a.map { |item| python_repr(item) }.join(", ") + "]"
      when Hash
        "{" + value.as_h.map { |k, v| "#{python_string_repr(k)}: #{python_repr(v)}" }.join(", ") + "}"
      else
        value.to_s
      end
    end

    private def python_string_repr(text : String) : String
      String.build do |io|
        io << '\''
        text.each_char do |char|
          case char
          when '\\' then io << "\\\\"
          when '\'' then io << "\\'"
          when '\n' then io << "\\n"
          when '\r' then io << "\\r"
          when '\t' then io << "\\t"
          else           io << char
          end
        end
        io << '\''
      end
    end

    # DconfPreference.read(): an empty stdout is an unset key (None), and
    # any non-zero rc is the module's own "dconf failed while reading"
    # failure - it never falls back to the schema default.
    private def read_current(bin : String, key : String) : {String?, PluginResult?}
      result = remote_exec("#{Shell.quote_arg(bin)} read #{Shell.quote_arg(key)}")
      if result[:exit_code] != 0
        return {nil, PluginResult.new(changed: false, failed: true,
          msg: "dconf failed while reading the value with error: #{result[:stderr]}",
          out: result[:stdout], err: result[:stderr])}
      end
      output = result[:stdout]
      {output.empty? ? nil : output.rstrip('\n'), nil}
    end

    private def write_value(bin : String, key : String, value : String?, check_mode : Bool) : PluginResult
      current, failure = read_current(bin, key)
      return failure if failure

      if value.nil?
        # canonical_value None returns False without touching the user
        # value, but a set key makes GLib's Variant.parse(type, None)
        # raise the TypeError the module never catches.
        unless current.nil?
          raise DconfCrash.new("Argument 1 does not allow None as a value")
        end
      else
        return PluginResult.new(changed: false, failed: false) if variants_are_equal(current, value)
      end
      return PluginResult.new(changed: true, failed: false) if check_mode

      # run_command drops a None argv element when building the command,
      # so `value: null` on an unset key runs `dconf write <key>` with no
      # value argument at all.
      argv = value.nil? ? [bin, "write", key] : [bin, "write", key, value]
      result = run_under_dbus(argv)
      if error = result[:failure]
        return error
      end
      unless result[:exit_code] == 0
        shown_value = value || "None"
        return PluginResult.new(changed: false, failed: true,
          msg: "dconf failed while writing key #{key}, value #{shown_value} with error: #{result[:stderr]}",
          out: result[:stdout], err: result[:stderr])
      end
      PluginResult.new(changed: true, failed: false)
    end

    private def reset_value(bin : String, key : String, check_mode : Bool) : PluginResult
      current, failure = read_current(bin, key)
      return failure if failure
      return PluginResult.new(changed: false, failed: false) if current.nil?
      return PluginResult.new(changed: true, failed: false) if check_mode

      result = run_under_dbus([bin, "reset", key])
      if error = result[:failure]
        return error
      end
      unless result[:exit_code] == 0
        return PluginResult.new(changed: false, failed: true,
          msg: "dconf failed while resetting the value with error: #{result[:stderr]}",
          out: result[:stdout], err: result[:stderr])
      end
      PluginResult.new(changed: true, failed: false)
    end

    # DconfPreference.variants_are_equal(): GLib parses the canonical
    # dconf text to learn its type, then parses the user's value AS that
    # type and compares the two GVariant values; any GError falls back to
    # plain string equality.
    private def variants_are_equal(current : String?, value : String) : Bool
      return false if current.nil?
      canonical = PluginHelpers::GVariant.parse(current)
      return current == value unless canonical
      user = PluginHelpers::GVariant.parse(value, canonical.type)
      return current == value unless user
      canonical.value.equals(user.value)
    end

    # DBusWrapper.run_command(): dconf's mutation has to happen inside a
    # D-Bus session, so the module looks for a session bus the invoking
    # user already runs and otherwise spawns one with dbus-run-session. A
    # dbus-run-session that cannot run at all (rc 127) is the wrapper's own
    # failure, not dconf's.
    private def run_under_dbus(argv : Array(String)) : NamedTuple(exit_code: Int32, stdout: String, stderr: String, failure: PluginResult?)
      address, session_failure = existing_dbus_session_address
      return {exit_code: 127, stdout: "", stderr: "", failure: session_failure} if session_failure

      if address
        command = argv.map { |arg| Shell.quote_arg(arg) }.join(' ')
        result = remote_exec(command, extra_env: {"DBUS_SESSION_BUS_ADDRESS" => address})
        return {exit_code: result[:exit_code], stdout: result[:stdout], stderr: result[:stderr], failure: nil}
      end

      runner = find_required_binary("dbus-run-session")
      unless runner
        return {exit_code: 127, stdout: "", stderr: "",
                failure: PluginResult.new(changed: false, failed: true,
                  msg: missing_executable_message("dbus-run-session"))}
      end
      command = ([runner] + argv).map { |arg| Shell.quote_arg(arg) }.join(' ')
      result = remote_exec(command)
      if result[:exit_code] == 127
        return {exit_code: 127, stdout: result[:stdout], stderr: result[:stderr],
                failure: PluginResult.new(changed: false, failed: true,
                  msg: "Failed to run passed-in command, dbus-run-session faced an internal error: #{result[:stderr]}")}
      end
      {exit_code: result[:exit_code], stdout: result[:stdout], stderr: result[:stderr], failure: nil}
    end

    # DBusWrapper._get_existing_dbus_session(): every process of the
    # invoking user that carries DBUS_SESSION_BUS_ADDRESS, in pid order,
    # verified with a dbus-send signal before it is trusted (a stale
    # address is common in ssh sessions). A missing dbus-send fails like
    # get_bin_path(required=True) - only when there IS a candidate to
    # verify.
    private def existing_dbus_session_address : {String?, PluginResult?}
      candidates = dbus_session_candidates
      return {nil, nil} if candidates.empty?

      dbus_send = find_required_binary("dbus-send")
      unless dbus_send
        return {nil, PluginResult.new(changed: false, failed: true,
          msg: missing_executable_message("dbus-send"))}
      end

      candidates.each do |candidate|
        probe = remote_exec([
          dbus_send, "--address=#{candidate}", "--type=signal", "/", "com.example.test",
        ].map { |arg| Shell.quote_arg(arg) }.join(' '))
        return {candidate, nil} if probe[:exit_code] == 0
      end
      {nil, nil}
    end

    # psutil.Process(pid).uids()[0] == os.getuid() and environ lookup,
    # read straight from /proc so a restricted task PATH cannot hide the
    # helper commands a shell scan would need.
    private def dbus_session_candidates : Array(String)
      uid = LibC.getuid.to_s
      entries = [] of {Int64, String}
      Dir.glob("/proc/[0-9]*").each do |dir|
        pid = File.basename(dir).to_i64?
        next unless pid
        status = File.read("#{dir}/status") rescue next
        real_uid = nil
        status.each_line do |line|
          if line.starts_with?("Uid:")
            real_uid = line.split[1]?
            break
          end
        end
        next unless real_uid == uid
        environ = File.read("#{dir}/environ") rescue next
        address = nil
        environ.split('\0').each do |entry|
          if entry.starts_with?("DBUS_SESSION_BUS_ADDRESS=")
            address = entry["DBUS_SESSION_BUS_ADDRESS=".size..]
            break
          end
        end
        next unless address
        entries << {pid, address}
      end
      entries.sort_by! { |(pid, _address)| pid }
      entries.map { |(_pid, address)| address }
    end
  end
end

input = STDIN.gets_to_end
config = JSON.parse(input)
plugin = Krikri::DconfPlugin.new(config)
plugin.run
