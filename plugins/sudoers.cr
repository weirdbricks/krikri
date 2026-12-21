#!/usr/bin/env crystal

require "json"
require "../src/krikri/base_plugin"
require "../src/krikri/plugin_helpers/ansible_arg_validation"
require "../src/krikri/plugin_helpers/ansible_splitlines"
require "../src/krikri/plugin_helpers/text_file_io"
require "../src/krikri/python_repr"

module Krikri
  # community.general.sudoers, ported from the 12.5.0 module's Sudoers
  # class: the write/matches/validate order, the single-key {changed}
  # result, and the Python exception text every failure path surfaces.
  class SudoersPlugin < BasePlugin
    include PluginHelpers::AnsibleArgValidation

    FILE_MODE = 0o440

    # Ansible's 12.5.0 argument_spec (no aliases; `defaults` arrived in
    # 13.1.0 and is rejected here to match the pinned release).
    SPEC = {
      "commands"     => %w[],
      "group"        => %w[],
      "host"         => %w[],
      "name"         => %w[],
      "noexec"       => %w[],
      "nopassword"   => %w[],
      "runas"        => %w[],
      "setenv"       => %w[],
      "state"        => %w[],
      "sudoers_path" => %w[],
      "user"         => %w[],
      "validation"   => %w[],
    }

    protected def bool_params : Array(String)
      %w[noexec nopassword setenv]
    end

    def execute : PluginResult
      if err = validate_arguments
        return err
      end

      name = @params["name"]? || ""
      state = @params["state"]? || "present"
      sudoers_path = @params["sudoers_path"]? || "/etc/sudoers.d"
      file = python_join(sudoers_path, name)
      check_mode = true?(@params["_ansible_check_mode"]?)

      return remove_rule(file, check_mode) if state == "absent"

      write_rule(file, check_mode)
    end

    # AnsibleModule setup surface, in errors[0] order (mutually exclusive
    # -> required -> types -> choices -> required_if -> unsupported).
    private def validate_arguments : PluginResult?
      if @params.has_key?("user") && @params.has_key?("group")
        return PluginResult.new(changed: false, failed: true,
          msg: "parameters are mutually exclusive: user|group")
      end

      unless @params.has_key?("name")
        return missing_required_error(["name"])
      end

      validate_bool_params!

      state = @params["state"]? || "present"
      if error = validate_choices_and_required_if(state)
        return error
      end

      if unsupported = unsupported_param_keys(@params, SPEC)
        unless unsupported.empty?
          return unsupported_params_error("community.general.sudoers", unsupported, SPEC)
        end
      end

      nil
    end

    private def validate_choices_and_required_if(state : String) : PluginResult?
      unless %w[present absent].includes?(state)
        return choices_error("state", %w[present absent], state)
      end

      validation = @params["validation"]? || "detect"
      unless %w[absent detect required].includes?(validation)
        return choices_error("validation", %w[absent detect required], validation)
      end

      if state == "present" && !@params.has_key?("commands")
        return PluginResult.new(changed: false, failed: true,
          msg: "state is present but all of the following are missing: commands")
      end
      nil
    end

    private def changed_result(changed : Bool) : PluginResult
      PluginResult.new(changed: changed, failed: false)
    end

    private def remove_rule(file : String, check_mode : Bool) : PluginResult
      return changed_result(false) unless File.exists?(file)
      unless check_mode
        begin
          File.delete(file)
        rescue ex : File::Error
          return failed_result(python_os_error(ex, file))
        end
      end
      changed_result(true)
    end

    private def write_rule(file : String, check_mode : Bool) : PluginResult # ameba:disable Metrics/CyclomaticComplexity
      validation = @params["validation"]? || "detect"

      # run() validates before it checks matches(), and validate() only
      # builds content() when visudo actually runs.
      content : String? = nil
      unless validation == "absent"
        visudo, lookup_error = find_visudo(validation)
        return lookup_error if lookup_error

        if visudo
          computed, err = compute_content
          return failed_result(err) if err
          content = computed
          if failure = validate_content(visudo, computed)
            return failure
          end
        end
      end

      if File.exists?(file)
        # matches() evaluates f.read() before self.content(), so an
        # unreadable file's error wins over an unbound-owner crash.
        current, read_err = read_text_file(file)
        return failed_result(read_err) if read_err

        if content.nil?
          computed, err = compute_content
          return failed_result(err) if err
          content = computed
        end

        mode = begin
          File.info(file).permissions.value & 0o777
        rescue ex : File::Error
          return failed_result(python_os_error(ex, file))
        end

        if current == content && mode == FILE_MODE
          return changed_result(false)
        end
      elsif check_mode
        # write() returns before content() in check mode, so a missing
        # destination needs no content (and no owner) here.
        return changed_result(true)
      end

      return changed_result(true) if check_mode

      # write() opens (and truncates/creates) the file before evaluating
      # self.content(), so content failures leave the opened file behind
      # and an open() error wins over a content() error.
      handle = begin
        File.open(file, "w", 0o666)
      rescue ex : File::Error
        return failed_result(python_os_error(ex, file))
      end
      begin
        if content.nil?
          computed, err = compute_content
          return failed_result(err) if err
          content = computed
        end
        final_content = content
        handle.print(final_content) if final_content
      ensure
        handle.close
      end

      begin
        File.chmod(file, FILE_MODE)
      rescue ex : File::Error
        return failed_result(python_os_error(ex, file))
      end

      changed_result(true)
    end

    # content()'s owner lookup has no else branch: neither owner set (or
    # an empty string, which is falsy to Python) raises UnboundLocalError
    # which main() catches as fail_json(msg=str(e)).
    private def compute_content : {String, String?} # ameba:disable Metrics/CyclomaticComplexity
      user = explicit_null_param?("user") ? nil : @params["user"]?
      group = explicit_null_param?("group") ? nil : @params["group"]?
      user = nil if user && user.empty?
      group = nil if group && group.empty?
      unless user || group
        return {"", "cannot access local variable 'owner' where it is not associated with a value"}
      end

      owner = user || "%#{group}"
      host = @params["host"]? || "ALL"
      noexec_str = true?(@params["noexec"]?) ? "NOEXEC:" : ""
      nopassword_str = true?(@params["nopassword"]?, default: true) ? "NOPASSWD:" : ""
      setenv_str = true?(@params["setenv"]?) ? "SETENV:" : ""
      # runas is checked with `is not None`: explicit null is None, while
      # the empty string is not None and renders "()".
      runas = explicit_null_param?("runas") ? nil : @params["runas"]?
      runas_str = runas.nil? ? "" : "(#{runas})"

      commands = parse_commands
      return {"", "can only join an iterable"} if commands.nil?

      commands_str = commands.join(", ")
      {"#{owner} #{host}=#{runas_str}#{noexec_str}#{nopassword_str}#{setenv_str} #{commands_str}\n", nil}
    end

    # check_type_list + elements=check_type_str: a scalar string comma-splits,
    # a scalar number/bool becomes a one-item list, and each list member is
    # stringified the way Python's str()/check_type_str does (None -> "").
    private def parse_commands : Array(String)?
      return nil if explicit_null_param?("commands")

      if native = non_string_param("commands")
        return commands_from_native(native)
      end

      raw = @params["commands"]?
      return [] of String unless raw

      parsed = JSON.parse(raw) rescue nil
      if parsed
        case parsed.raw
        when Array
          return parsed.as_a.map { |item| python_element_str(item) }
        when Hash
          return [raw]
        end
      end
      raw.split(",")
    end

    private def commands_from_native(native : JSON::Any) : Array(String)?
      case raw = native.raw
      when Nil            then nil
      when Array          then native.as_a.map { |item| python_element_str(item) }
      when String         then raw.split(",")
      when Bool           then [raw ? "True" : "False"]
      when Int64, Float64 then [raw.to_s]
      else                     [python_repr(native)]
      end
    end

    private def python_element_str(value : JSON::Any) : String
      case raw = value.raw
      when Nil            then ""
      when String         then raw
      when Bool           then raw ? "True" : "False"
      when Int64, Float64 then raw.to_s
      else                     python_repr(value)
      end
    end

    private def python_repr(value : JSON::Any) : String
      case raw = value.raw
      when Hash(String, JSON::Any)
        "{" + raw.map { |key, item| "#{PythonRepr.string(key)}: #{python_repr(item)}" }.join(", ") + "}"
      when Array(JSON::Any)
        "[" + raw.map { |item| python_repr(item) }.join(", ") + "]"
      when String then PythonRepr.string(raw)
      when Nil    then "None"
      when Bool   then raw ? "True" : "False"
      else             raw.to_s
      end
    end

    # module.get_bin_path("visudo", required=validation == "required"):
    # PATH first, then the existing sbin dirs basic.py appends.
    private def find_visudo(validation : String) : {String?, PluginResult?}
      paths = missing_executable_search_paths
      paths.each do |dir|
        next if dir.empty?
        candidate = python_join(dir, "visudo")
        if File.exists?(candidate) && !File.directory?(candidate) && File.executable?(candidate)
          return {candidate, nil}
        end
      end
      if validation == "required"
        msg = PluginHelpers::GetBinPath.missing_executable_error("visudo", paths.join(':'))
        return {nil, failed_result(msg)}
      end
      {nil, nil}
    end

    private def validate_content(visudo : String, content : String) : PluginResult?
      stdout_io = IO::Memory.new
      stderr_io = IO::Memory.new
      status = begin
        # run_command(data=...) appends a newline to data before writing it.
        Process.run(visudo, ["-c", "-f", "-"], input: IO::Memory.new(content + "\n"),
          output: stdout_io, error: stderr_io)
      rescue File::Error | File::NotFoundError
        return PluginResult.new(changed: false, failed: true,
          msg: "Error executing command.", cmd: [visudo, "-c", "-f", "-"])
      end
      return nil if status.success?

      stdout_out = stdout_io.to_s
      err = stderr_io.to_s
      # fail_json(msg=..., stdout=stdout, stderr=stderr); the action adds
      # the *_lines pair to the registered result.
      PluginResult.new(changed: false, failed: true,
        msg: "Failed to validate sudoers rule:\n#{stdout_out.empty? ? err : stdout_out}",
        stdout: stdout_out, stderr: err,
        stdout_lines: PluginHelpers::AnsibleSplitlines.split(stdout_out),
        stderr_lines: PluginHelpers::AnsibleSplitlines.split(err))
    end

    private def read_text_file(path : String) : {String?, String?}
      bytes = begin
        File.read(path).to_slice
      rescue ex : File::Error
        return {nil, python_os_error(ex, path)}
      rescue ex : IO::Error
        return {nil, "[Errno 21] Is a directory: '#{path}'"} if File.directory?(path)
        return {nil, ex.message || "OSError"}
      end
      text, err = PluginHelpers::TextFileIO.decode(bytes, "utf-8")
      return {nil, err} if err
      {text, nil}
    end

    # os.path.join: an absolute second component discards the first, and
    # an empty second component keeps the trailing separator.
    private def python_join(base : String, name : String) : String
      return name if name.starts_with?('/')
      return name if base.empty?
      base.ends_with?('/') ? base + name : base + "/" + name
    end

    private def python_os_error(ex : File::Error, path : String) : String
      if err = ex.os_error
        "[Errno #{err.value}] #{err.message}: '#{path}'"
      else
        ex.message || "OSError"
      end
    end

    private def failed_result(msg : String) : PluginResult
      PluginResult.new(changed: false, failed: true, msg: msg)
    end
  end
end

input = STDIN.gets_to_end
config = JSON.parse(input)
plugin = Krikri::SudoersPlugin.new(config)
plugin.run
