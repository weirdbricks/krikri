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
# Ported from community.general 13.2.0's dconf.py: the argspec, the three
# states (present/absent/read), the GVariant-aware equality its write() and
# reset() decide `changed` with, and the D-Bus wrapper every mutation runs
# under (dbus-run-session unless the user already has a usable session bus).
# NOT ported: the module's gi/psutil import probes and the "using string
# comparison" deprecation they emit when gi is missing - warning-tier text
# that never changes a task's own result.
require "json"
require "../src/krikri/base_plugin"

module Krikri
  class DconfPlugin < BasePlugin
    STATE_CHOICES = %w[present absent read]

    # GVariant's textual type keywords: `dconf read` prints one only when
    # the key's type cannot be inferred from a schema, and the module parses
    # the user's value AS that type before comparing, so the keyword itself
    # is never part of the comparison.
    VARIANT_TYPE_KEYWORDS = %w[
      boolean byte int16 uint16 int32 uint32 int64 uint64 double string
      objectpath signature bytestring handle variant
    ]

    def execute : PluginResult
      state = @params["state"]? || "present"
      unless STATE_CHOICES.includes?(state)
        return PluginResult.new(changed: false, failed: true,
          msg: "value of state must be one of: #{STATE_CHOICES.join(", ")}, got: #{state}")
      end

      key = @params["key"]?
      unless key
        return PluginResult.new(changed: false, failed: true, msg: "missing required arguments: key")
      end

      if state == "present" && (explicit_null_param?("value") || !@params.has_key?("value"))
        return PluginResult.new(changed: false, failed: true,
          msg: "state is present but all of the following are missing: value")
      end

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
    # and a list param as its Python repr (`['a', 'b']`).
    private def desired_value_text : String
      if native = non_string_param("value")
        return python_repr(native)
      end
      if members = non_string_member_list("value")
        return python_repr(JSON::Any.new(members))
      end
      @params["value"]
    end

    # Python's repr() of a value, which is what str() yields for the
    # non-scalar types a dconf value can be written as.
    private def python_repr(value : JSON::Any) : String
      case value.raw
      when String
        "'" + value.as_s.gsub('\\', "\\\\").gsub('\'', "\\'") + "'"
      when Bool
        value.as_bool ? "True" : "False"
      when Nil
        "None"
      when Array
        "[" + value.as_a.map { |item| python_repr(item) }.join(", ") + "]"
      when Hash
        "{" + value.as_h.map { |k, v| "#{python_repr(JSON::Any.new(k))}: #{python_repr(v)}" }.join(", ") + "}"
      else
        value.to_s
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

    private def write_value(bin : String, key : String, value : String, check_mode : Bool) : PluginResult
      current, failure = read_current(bin, key)
      return failure if failure
      return PluginResult.new(changed: false, failed: false) if variants_are_equal(current, value)
      return PluginResult.new(changed: true, failed: false) if check_mode

      result = run_under_dbus([bin, "write", key, value])
      if error = result[:failure]
        return error
      end
      unless result[:exit_code] == 0
        return PluginResult.new(changed: false, failed: true,
          msg: "dconf failed while writing key #{key}, value #{value} with error: #{result[:stderr]}",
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

    # DconfPreference.variants_are_equal(): the canonical text `dconf read`
    # printed carries the value's type, and the user's value is parsed AS
    # that type - so `value: 0` matches the bare `0` a schemad uint32 key
    # reads back as, and a list written without spaces still matches the
    # spaces dconf prints. A pair that cannot be parsed that way falls back
    # to plain string equality (the module's own no-GLib path), which a
    # quoted-vs-bare mismatch ("'abc'" against "abc") also lands on: parsing
    # an unquoted string as GVariant's `s` type raises, so those stay
    # unequal and the task reports changed.
    private def variants_are_equal(current : String?, value : String) : Bool
      return false if current.nil?
      canonical_atoms = variant_atoms(current)
      user_atoms = variant_atoms(value)
      return current == value if canonical_atoms.nil? || user_atoms.nil?
      canonical_atoms == user_atoms
    end

    # GVariant's textual form, reduced to comparable atoms: type keywords
    # and whitespace dropped, strings keep their quoting (so a quoted and a
    # bare spelling stay distinct), numbers normalize, booleans become
    # `b:true`/`b:false`. nil when the text is not parseable that way.
    private def variant_atoms(text : String) : Array(String)?
      atoms = [] of String
      chars = text.chars
      index = 0
      while index < chars.size
        char = chars[index]
        case char
        when ' ', '\t', '\n'
          index += 1
        when '[', ']', '{', '}', '(', ')', ','
          atoms << char.to_s
          index += 1
        when '\''
          literal, next_index = read_variant_string(chars, index)
          return nil unless literal
          atoms << "q:#{literal}"
          index = next_index
        when '@'
          index += 1
          while index < chars.size && !variant_delimiter?(chars[index])
            index += 1
          end
        else
          start = index
          while index < chars.size && !variant_delimiter?(chars[index])
            index += 1
          end
          word = chars[start...index].join
          next if VARIANT_TYPE_KEYWORDS.includes?(word)
          atoms << variant_word_atom(word)
        end
      end
      atoms
    end

    private def variant_delimiter?(char : Char) : Bool
      char.in?(' ', '\t', '\n', '[', ']', '{', '}', '(', ')', ',', '\'')
    end

    private def variant_word_atom(word : String) : String
      case word
      when "true"  then "b:true"
      when "false" then "b:false"
      else
        if word.matches?(/\A-?\d+\z/)
          "n:#{word.to_i64}"
        elsif word.matches?(/\A-?\d+\.\d+\z/)
          # 1.5 and 1.50 are the same double to GVariant's parser.
          "f:#{word.to_f64}"
        else
          "w:#{word}"
        end
      end
    end

    # A single-quoted GVariant string: the escapes its parser accepts are
    # the C ones, and only the quote and backslash decide equality.
    private def read_variant_string(chars : Array(Char), index : Int32) : {String?, Int32}
      literal = String::Builder.new
      index += 1
      while index < chars.size
        char = chars[index]
        case char
        when '\''
          return {literal.to_s, index + 1}
        when '\\'
          index += 1
          return {nil, index} if index >= chars.size
          literal << chars[index]
        else
          literal << char
        end
        index += 1
      end
      {nil, index}
    end

    # DBusWrapper.run_command(): dconf's mutation has to happen inside a
    # D-Bus session, so the module looks for a session bus the invoking
    # user already runs and otherwise spawns one with dbus-run-session. A
    # dbus-run-session that cannot run at all (rc 127) is the wrapper's own
    # failure, not dconf's.
    private def run_under_dbus(argv : Array(String)) : NamedTuple(exit_code: Int32, stdout: String, stderr: String, failure: PluginResult?)
      command : Array(String)
      if address = existing_dbus_session_address
        command = ["env", "DBUS_SESSION_BUS_ADDRESS=#{address}"] + argv
      else
        runner = find_required_binary("dbus-run-session")
        unless runner
          return {exit_code: 127, stdout: "", stderr: "",
                  failure: PluginResult.new(changed: false, failed: true,
                    msg: missing_executable_message("dbus-run-session"))}
        end
        command = [runner] + argv
      end

      result = remote_exec(command.map { |arg| Shell.quote_arg(arg) }.join(' '))
      if command.size == argv.size + 1 && result[:exit_code] == 127
        return {exit_code: 127, stdout: result[:stdout], stderr: result[:stderr],
                failure: PluginResult.new(changed: false, failed: true,
                  msg: "Failed to run passed-in command, dbus-run-session faced an internal error: #{result[:stderr]}")}
      end
      {exit_code: result[:exit_code], stdout: result[:stdout], stderr: result[:stderr], failure: nil}
    end

    # DBusWrapper._get_existing_dbus_session(): every process of the
    # invoking user that carries DBUS_SESSION_BUS_ADDRESS, in pid order,
    # verified with a dbus-send signal before it is trusted (a stale
    # address is common in ssh sessions).
    private def existing_dbus_session_address : String?
      candidates = dbus_session_candidates
      return nil if candidates.empty?

      dbus_send = find_required_binary("dbus-send")
      return nil unless dbus_send

      candidates.each do |candidate|
        probe = remote_exec([dbus_send, "--address=#{candidate}", "--type=signal", "/", "com.example.test"]
          .map { |arg| Shell.quote_arg(arg) }.join(' '))
        return candidate if probe[:exit_code] == 0
      end
      nil
    end

    DBUS_CANDIDATE_SCRIPT = <<-'SH'
      uid=$(id -u)
      for dir in /proc/[0-9]*; do
        [ -r "$dir/environ" ] || continue
        owner=$(awk '/^Uid:/{print $2}' "$dir/status" 2>/dev/null)
        [ "$owner" = "$uid" ] || continue
        address=$(tr '\0' '\n' < "$dir/environ" 2>/dev/null | sed -n 's/^DBUS_SESSION_BUS_ADDRESS=//p')
        [ -n "$address" ] || continue
        printf '%s\t%s\n' "${dir##*/}" "$address"
      done
      SH

    private def dbus_session_candidates : Array(String)
      output = remote_exec(DBUS_CANDIDATE_SCRIPT)[:stdout].to_s
      entries = [] of {Int64, String}
      output.each_line do |line|
        pid_text, separator, address = line.chomp.partition('\t')
        next if separator.empty?
        pid = pid_text.to_i64?
        next if pid.nil?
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
