#!/usr/bin/env crystal

require "json"
require "../src/krikri/base_plugin"
require "../src/krikri/plugin_helpers/ansible_arg_validation"
require "../src/krikri/plugin_helpers/kernel_blacklist_file"
require "../src/krikri/plugin_helpers/invocation_serial"

module Krikri
  # kernel_blacklist plugin (community.general.kernel_blacklist) -
  # adds/removes `blacklist <module>` entries in a modprobe.d file.
  #
  # Pure file editing - the Ansible module never touches modprobe itself
  # (blacklisting only affects the NEXT probe/load, never an
  # already-loaded module), so neither does this. Params:
  # - name: required. Kernel module name.
  # - state: present (default) / absent.
  # - blacklist_file: target file, default
  #   /etc/modprobe.d/blacklist-ansible.conf (the Ansible module's own
  #   default - not the historical /etc/modprobe.d/blacklist.conf).
  #
  # Mirrors the Ansible module's (StateModuleHelper) flow exactly:
  # __init_module__ creates a missing file with an append open BEFORE
  # any check-mode gate and counts the creation as a change on its own
  # (state=absent against a missing file still reports changed=true),
  # entries match `^blacklist\s+<name>$` on stripped non-comment lines,
  # lines are read with a right-strip (trailing whitespace lost on
  # rewrite), and the write happens only when changed and not in check
  # mode. Ansible's result carries no msg key (only the output_params
  # name/state), so the msg stays empty here - an empty msg is omitted
  # from the result JSON, and `msg | default('none')` sees the same
  # 'none' Ansible reports.
  #
  # Every OSError the Python module can raise (append-create, read,
  # the quit-time backup and write) surfaces through
  # module_fails_on_exception as the wrapped exception result carrying
  # whatever VarDict state exists at that point (issue #2561,
  # live-verified against Ansible 2.21.6 + community.general 12.5.0):
  # an init-time failure carries only name/state/filename, a quit-time
  # failure additionally carries the post-state lines/is_blacklisted.
  class KernelBlacklistPlugin < BasePlugin
    include PluginHelpers::AnsibleArgValidation

    # Ansible's argument_spec (community.general kernel_blacklist.py) - no
    # aliases, so the unsupported-params message has no parenthetical.
    # Note the choices declaration order (absent, present) - Ansible's
    # choices error lists them in that order.
    SPEC = {
      "blacklist_file" => %w[],
      "name"           => %w[],
      "state"          => %w[],
    }

    # AnsibleModule setup surface, in the validator's errors[0]
    # order (arg_spec.py: required -> choices -> unsupported). No
    # bool/int params in the spec, so no type checks.
    private def validate_arguments : PluginResult?
      unless @params["name"]?
        return missing_required_error(["name"])
      end

      state = @params["state"]? || "present"
      unless %w[present absent].includes?(state)
        return choices_error("state", %w[absent present], state)
      end

      if unsupported = unsupported_param_keys(@params, SPEC)
        unless unsupported.empty?
          return unsupported_params_error("community.general.kernel_blacklist", unsupported, SPEC)
        end
      end

      nil
    end

    def execute : PluginResult
      if error = validate_arguments
        return error
      end

      name = @params["name"]
      state = @params["state"]? || "present"
      file = @params["blacklist_file"]? || "/etc/modprobe.d/blacklist-ansible.conf"
      check_mode = true?(@params["_ansible_check_mode"]?)

      # Ansible's __init_module__ creates a missing file with an append
      # open BEFORE any check-mode gate (and before evaluating the
      # state), and counts the creation as a change on its own -
      # state=absent against a missing file still reports changed=true.
      # The append open can't create parent directories: a missing
      # parent fails the module with the wrapped OSError wording
      # (live-verified in the real container, where /etc/modprobe.d
      # doesn't exist until kmod does).
      file_existed = File.exists?(file)
      unless file_existed
        begin
          # kernel_blacklist.py creates it with a bare `open(path, "a")`,
          # which asks the kernel for 0666 and lets the process umask take
          # the rest (0644 under the reference images' 022, 0664 under the
          # developer default 002). File.touch would pin 0644 instead and
          # silently drop the umask's group-write bit.
          File.open(file, "a", perm: 0o666) { }
        rescue ex : File::Error
          return failed_result(name, state, file, oserror_msg(ex, file))
        end
      end
      lines, read_failure = read_lines(file, file_existed)
      if read_failure
        return failed_result(name, state, file, read_failure)
      end

      initial_lines = lines || [] of String
      new_lines, changed, is_blacklisted = PluginHelpers::KernelBlacklistFile.apply(lines, name, state)

      if changed && !check_mode
        if write_failure = write_lines(file, file_existed, new_lines)
          return failed_result(name, state, file, write_failure,
            lines: new_lines, is_blacklisted: is_blacklisted, initial_lines: initial_lines)
        end
      end

      # Real StateModuleHelper output (live-verified against Ansible 2.21.6
      # + community.general 12.5.0):
      # changed, name, state, filename, lines, is_blacklisted.
      # --diff appends the VarDict diff for `lines` (the module's only
      # diff-flagged variable) after every output variable.
      PluginResult.new(
        changed: changed,
        failed: false,
        name: name,
        state: state,
        filename: file,
        lines: new_lines,
        is_blacklisted: is_blacklisted,
        diff: PluginHelpers::KernelBlacklistFile.diff_payload(initial_lines, new_lines, diff_mode?),
        key_order: ["changed", "name", "state", "filename", "lines", "is_blacklisted", "diff"],
      )
    end

    # __init_module__ reads an existing file's lines right-stripped; a
    # missing file keeps nil lines so apply() can count its creation.
    # Returns the lines (nil for a just-created file) and, on failure,
    # the wrapped message real's module_fails_on_exception prints.
    private def read_lines(file : String, file_existed : Bool) : {Array(String)?, String?}
      return {nil, nil} unless file_existed
      begin
        {File.read_lines(file).map(&.rstrip), nil}
      rescue ex : File::Error
        {nil, oserror_msg(ex, file)}
      rescue ex : IO::Error
        # open(2) succeeds on a directory and the read is what fails,
        # which Crystal surfaces as a bare IO::Error; CPython refuses at
        # open with IsADirectoryError, so the transcript real prints is
        # EISDIR (the same shape pamd reports).
        msg = File.directory?(file) ? oserror_text(Errno::EISDIR, file) : wrapped_msg(phrase_io_error(ex.message || ""))
        {nil, msg}
      end
    end

    # __quit_module__ backs an already-existing file up before rewriting
    # it and registers the backup for deletion on exit (the backup is a
    # write-safety net, never a leftover) - a backup failure raises
    # BEFORE the write, so the file is untouched. A file created by the
    # append open above is empty either way and backup_local's
    # exists-check finds nothing to back up. On a write failure the
    # exception skips exit_json, so the registered cleanup never runs
    # and real leaves the backup behind (live-verified, issue #2561).
    # Returns the wrapped failure message, or nil after a clean write.
    private def write_lines(file : String, file_existed : Bool, new_lines : Array(String)) : String?
      backup_path : String? = nil
      if file_existed
        backup_path = "#{file}.#{PluginInvocation.serial}.#{Time.local.to_s("%Y-%m-%d@%H:%M:%S")}~"
        begin
          if path = backup_path
            copy_preserving(file, path)
          end
        rescue File::Error | IO::Error
          return wrapped_msg("Could not make backup of '#{file}' to '#{backup_path}'.")
        end
      end
      begin
        File.write(file, new_lines.map { |line| line + "\n" }.join)
      rescue ex : File::Error
        return oserror_msg(ex, file)
      rescue ex : IO::Error
        return wrapped_msg(phrase_io_error(ex.message || ""))
      end
      File.delete?(backup_path) if backup_path
      nil
    end

    # shutil.copy2 also preserves the times, but only the mode is
    # observable here: the backup is deleted on success, and on a
    # write failure its mode lands in the host's state delta while
    # its timestamps never do.
    private def copy_preserving(src : String, dest : String) : Nil
      File.copy(src, dest)
      File.chmod(dest, File.info(src).permissions)
    end

    private def wrapped_msg(detail : String) : String
      "Module failed with exception: #{detail}"
    end

    # Python's OSError str: "[Errno N] <strerror>: '<path>'".
    private def oserror_text(errno : Errno, file : String) : String
      wrapped_msg("[Errno #{errno.value}] #{errno.message}: '#{file}'")
    end

    private def oserror_msg(ex : File::Error, file : String) : String
      errno = ex.os_error.as?(Errno)
      errno ? oserror_text(errno, file) : wrapped_msg(ex.message || "")
    end

    # Crystal's IO::Error for a failed read/write carries no errno slot;
    # the directory case is the one reachable here (writes go through
    # File.write's File::AccessDeniedError), so anything else keeps
    # Crystal's own wording inside the module's wrapper.
    private def phrase_io_error(message : String) : String
      message
    end

    # Ansible's failure result carries the module's own state surface along
    # with the message: the resolved filename, the module name, the
    # requested state, and the output/vars dicts (StateModuleHelper's
    # output_params under both keys). A quit-time failure (backup/write)
    # additionally carries the post-state lines/is_blacklisted, because
    # __init_module__ already set them - and under --diff the real lines
    # diff, which module_helper merges into output but not into vars.
    private def failed_result(name : String, state : String, file : String, msg : String,
                              lines : Array(String)? = nil, is_blacklisted : Bool? = nil,
                              initial_lines : Array(String)? = nil) : PluginResult
      vars = {
        "name"     => JSON::Any.new(name),
        "state"    => JSON::Any.new(state),
        "filename" => JSON::Any.new(file),
      }
      if disconnected = lines
        vars["lines"] = JSON::Any.new(disconnected.map { |line| JSON::Any.new(line) })
      end
      if disconnected = is_blacklisted
        vars["is_blacklisted"] = JSON::Any.new(disconnected)
      end
      output = vars.dup
      # module_helper merges the VarDict's diff into the output dict under
      # --diff - empty here for an init-time failure, because the OSError
      # raise happens before __init_module__ sets any diff-flagged
      # variable - and the module_fails_on_exception decorator spreads
      # that same dict at the top level. `vars` stays diff-free (real
      # 2.21.6 register dump).
      if diff_mode?
        diff = if initial_lines && (post = lines)
                 PluginHelpers::KernelBlacklistFile.diff_payload(initial_lines, post, true) ||
                   JSON::Any.new({} of String => JSON::Any)
               else
                 JSON::Any.new({} of String => JSON::Any)
               end
        output["diff"] = diff
      end
      result = PluginResult.new(changed: false, failed: true, msg: msg,
        filename: file, name: name, state: state,
        output: JSON::Any.new(output), vars: JSON::Any.new(vars),
        diff: diff_mode? ? output["diff"] : nil,
        # Real 2.21.6 register order: fail_json's own kwargs (msg, output,
        # vars) first, then the output dict it spreads (name, state,
        # filename, then lines/is_blacklisted when set), with the 2.21
        # task-result leading keys moved ahead.
        key_order: ["failed", "msg", "diff", "output", "vars", "name", "state", "filename", "lines", "is_blacklisted"])
      # A nil lines/is_blacklisted would serialize as JSON null through
      # the kwargs path; real simply has no such key on an init-time
      # failure, so only the quit-time surface joins the result.
      if disconnected = lines
        result.extra["lines"] = JSON::Any.new(disconnected.map { |line| JSON::Any.new(line) })
      end
      if disconnected = is_blacklisted
        result.extra["is_blacklisted"] = JSON::Any.new(disconnected)
      end
      result
    end
  end
end

# Plugin entry point
input = STDIN.gets_to_end
config = JSON.parse(input)

plugin = Krikri::KernelBlacklistPlugin.new(config)
plugin.run
