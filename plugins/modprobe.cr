#!/usr/bin/env crystal

require "json"
require "../src/krikri/base_plugin"
require "../src/krikri/plugin_helpers/modprobe_command"
require "../src/krikri/plugin_helpers/get_bin_path"

module Krikri
  # modprobe plugin - loads/unloads a kernel module. Compatible (for
  # the parameters implemented here) with Ansible's community.general.
  # modprobe module.
  #
  # Supported parameters:
  # - name (required)
  # - state: present (default) / absent
  # - check_mode
  #
  # Idempotency: checked via /sys/module/<name>'s existence (the same
  # thing `lsmod` itself reads from) rather than shelling to `lsmod`
  # and grepping its output.
  #
  # Binary resolution: real modprobe.py calls
  # `module.get_bin_path("modprobe", required=True)` in its __init__,
  # BEFORE any state check - so even `state: absent` against a module
  # that isn't loaded fails with `Failed to find required executable
  # "modprobe" in paths: ...` when the binary is missing (e.g. a
  # container without kmod). This plugin used to short-circuit on the
  # /sys/module check first and report "already unloaded" as success in
  # exactly that situation - a false success Ansible doesn't
  # produce. Found via an ad-hoc CLI comparison sweep against
  # ansible, 2026-09-13.
  #
  # - params: extra modprobe arguments (e.g. "numdummies=2") passed
  #   straight to `modprobe <name> <params>` at load time - verified
  #   against real community.general modprobe.py's observed behavior: only
  #   ever applied when the module ISN'T already loaded (`load_module`
  #   is only called from `not modprobe.module_loaded()`), so on an
  #   already-loaded module `params:` has zero effect and is never
  #   re-checked against what's currently loaded - `state: present`
  #   against an already-loaded module is a pure no-op regardless of
  #   `params:`, matching that exactly.
  #
  # - persistent: disabled (default) / present / absent - makes the
  #   module survive a reboot by writing (or commenting out) entries
  #   under /etc/modules-load.d and /etc/modprobe.d, exactly as real
  #   modprobe.py's load_module_permanent()/unload_module_permanent() do.
  #   This plugin used to accept and then ignore the option, so a
  #   `persistent: present` task that real ansible reports as `changed`
  #   (and whose files a host-state comparison sees) came back `ok` with
  #   nothing written. Found by a parity review of the module's option
  #   surface, 2026-12-12 (issue #2547).
  class ModprobePlugin < BasePlugin
    # Real modprobe.py's own constants. The environment overrides exist
    # only so the regression test can point both directories at a
    # scratch path - a host actually using the module must see the real
    # ones (same pattern as the modules.builtin probe below).
    MODULES_LOAD_DIR = "/etc/modules-load.d"
    MODPROBE_DIR     = "/etc/modprobe.d"

    def execute : PluginResult
      # AnsibleModule validates the argument spec BEFORE anything
      # else runs (before get_bin_path, before any state check) - so a
      # bad state or missing name must win even when the modprobe binary
      # is missing. Verified live: with the binary hidden, Ansible
      # still reports "value of state must be one of: ..." first.
      name = @params["name"]?
      return PluginResult.new(changed: false, failed: true, msg: "missing required arguments: name") unless name

      state = @params["state"]? || "present"
      unless state == "present" || state == "absent"
        return PluginResult.new(changed: false, failed: true, msg: "value of state must be one of: absent, present, got: #{state}")
      end

      if persistent = @params["persistent"]?
        unless persistent == "disabled" || persistent == "present" || persistent == "absent"
          return PluginResult.new(changed: false, failed: true, msg: "value of persistent must be one of: disabled, present, absent, got: #{persistent}")
        end
      end

      check_mode = true?(@params["_ansible_check_mode"]?)

      # Real modprobe.py resolves (and requires) the binary before
      # looking at module state at all - reproduce that ordering, or a
      # host without kmod gets "already unloaded" success instead of
      # Ansible's executable-not-found failure.
      modprobe_path = find_modprobe_binary
      unless modprobe_path
        return PluginResult.new(
          changed: false,
          failed: true,
          msg: PluginHelpers::GetBinPath.missing_executable_error("modprobe", @modprobe_searched_paths)
        )
      end

      loaded = module_loaded(name)
      if loaded.is_a?(String)
        return module_check_failure(name, state, loaded)
      end

      if state == "present"
        result = ensure_loaded(modprobe_path, name, loaded, check_mode)
      else
        result = ensure_unloaded(modprobe_path, name, loaded, check_mode)
      end

      apply_persistent(result, name, check_mode)
    end

    # main() runs the persistent branch after the state branch, from the
    # same result dict: load_module()/unload_module() exit through
    # fail_json, so a failed state branch never reaches here, while a
    # successful one only seeds `changed` - the persistent half can still
    # set it (and is the whole answer when state was a no-op).
    private def apply_persistent(result : PluginResult, name : String, check_mode : Bool) : PluginResult
      return result if result.failed?

      result.changed = true if persist(name, check_mode)
      result
    end

    # Real main()'s persistent branch: only the two non-default values
    # touch the filesystem, and each is gated on the CURRENT on-disk
    # state (not on the module's loaded state), so a second run is a
    # no-op. load/unload_module_permanent() mark `changed` even in check
    # mode - the writes are what check mode skips, not the verdict.
    private def persist(name : String, check_mode : Bool) : Bool
      case @params["persistent"]? || "disabled"
      when "present"
        return false if module_is_loaded_persistently?(name) && params_recorded?(name)
        load_module_permanent(name, check_mode)
      when "absent"
        return false unless module_is_loaded_persistently?(name) || !permanent_params(name).empty?
        unload_module_permanent(name, check_mode)
      else
        false
      end
    end

    private def load_module_permanent(name : String, check_mode : Bool) : Bool
      changed = false
      unless module_is_loaded_persistently?(name)
        create_module_file(name, check_mode)
        changed = true
      end
      unless params_recorded?(name)
        # disable_old_params() rewrites EVERY modprobe.d file holding an
        # `options <name> ...` line before the new options file lands, so
        # an entry recorded in another file is commented out rather than
        # left beside the new one.
        disable_old_params(name, check_mode)
        create_module_options_file(name, check_mode)
        changed = true
      end
      changed
    end

    private def unload_module_permanent(name : String, check_mode : Bool) : Bool
      changed = false
      if module_is_loaded_persistently?(name)
        disable_module_permanent(name, check_mode)
        changed = true
      end
      unless permanent_params(name).empty?
        disable_old_params(name, check_mode)
        changed = true
      end
      changed
    end

    # A module is recorded for reboot when any file under
    # /etc/modules-load.d holds a line that is just its name (real's
    # `^ *<name> *(?:[#;].*)?\n?\Z`), so a trailing comment is ignored
    # but a commented-OUT line ("#<name>") does not count.
    private def module_is_loaded_persistently?(name : String) : Bool
      regex = Regex.new("\\A *#{Regex.escape(name)} *(?:[#;].*)?\\n?\\z")
      files_in(modules_load_dir).any? do |path|
        python_readlines(path).any? { |line| regex.matches?(line) }
      end
    end

    # The `key=value` tokens already recorded for this module across
    # every modprobe.d file (real's params_is_set compares these as a
    # SET, so reordering `params:` is not a change).
    private def permanent_params(name : String) : Set(String)
      regex = Regex.new("\\Aoptions #{Regex.escape(name)} (\\w+=\\S+) *(?:[#;].*)?\\n?\\z")
      values = Set(String).new
      files_in(modprobe_dir).each do |path|
        python_readlines(path).each do |line|
          if match = regex.match(line)
            values << match[1]
          end
        end
      end
      values
    end

    private def params_recorded?(name : String) : Bool
      wanted = (@params["params"]? || "").split.to_set
      wanted == permanent_params(name)
    end

    private def create_module_file(name : String, check_mode : Bool) : Nil
      return if check_mode
      # Python's bare open(path, "w") asks for 0666 and lets the process
      # umask take the rest (0644 under the reference images' 022) -
      # Crystal's default 0644 would drop the umask's group-write bit.
      File.open(module_file_path(name), "w", perm: 0o666) { |file| file << "#{name}\n" }
    end

    # Real module_options_file_content: one `options <name> <param>` line
    # per whitespace-separated params token, then a trailing newline -
    # with no params that is a lone "\n".
    private def create_module_options_file(name : String, check_mode : Bool) : Nil
      return if check_mode
      content = "#{(@params["params"]? || "").split.map { |param| "options #{name} #{param}" }.join('\n')}\n"
      File.open(options_file_path(name), "w", perm: 0o666) { |file| file << content }
    end

    # Real disable_old_params()/disable_module_permanent() read the file
    # with readlines() and write "\n".join(lines): every line it keeps
    # still carries its own newline, so a multi-line file gains a blank
    # line after each entry. Reproduced byte for byte because the file's
    # hash is what a host-state comparison sees.
    private def disable_old_params(name : String, check_mode : Bool) : Nil
      comment_matching(modprobe_dir, Regex.new("\\Aoptions #{Regex.escape(name)} \\w+=\\S+ *(?:[#;].*)?\\n?\\z"), check_mode)
    end

    private def disable_module_permanent(name : String, check_mode : Bool) : Nil
      comment_matching(modules_load_dir, Regex.new("\\A *#{Regex.escape(name)} *(?:[#;].*)?\\n?\\z"), check_mode)
    end

    private def comment_matching(dir : String, regex : Regex, check_mode : Bool) : Nil
      files_in(dir).each do |path|
        lines = python_readlines(path)
        content_changed = false
        commented = lines.map do |line|
          next line unless regex.matches?(line)
          content_changed = true
          "##{line}"
        end
        next unless content_changed && !check_mode
        File.write(path, commented.join('\n'))
      end
    end

    # os.listdir + isfile: a missing directory yields no files (real's
    # modules_files/modprobe_files fallback), while an unwritable one
    # still raises where Python would raise.
    private def files_in(dir : String) : Array(String)
      return [] of String unless Dir.exists?(dir)
      Dir.children(dir).map { |child| File.join(dir, child) }.select { |path| File.file?(path) }.sort!
    end

    # Python readlines() keeps each line's terminator, which every
    # regex and the "\n".join() rewrite above depend on.
    private def python_readlines(path : String) : Array(String)
      File.read(path).lines(chomp: false)
    end

    private def modules_load_dir : String
      ENV["KRIKRI_MODPROBE_MODULES_LOAD_DIR"]? || MODULES_LOAD_DIR
    end

    private def modprobe_dir : String
      ENV["KRIKRI_MODPROBE_MODPROBE_DIR"]? || MODPROBE_DIR
    end

    private def module_file_path(name : String) : String
      File.join(modules_load_dir, "#{name}.conf")
    end

    private def options_file_path(name : String) : String
      File.join(modprobe_dir, "#{name}.conf")
    end

    # module_loaded() fails through fail_json(msg=f"{e}",
    # exception=traceback.format_exc(), **self.result), so the failure
    # still carries the result property's name/params/state, exactly like
    # the load/unload failures below - live-verified against ansible-core
    # 2.21.6 in a container without modules.builtin, whose registered
    # result reads changed, failed, exception, msg, name, params, state
    # (issue #1370).
    private def module_check_failure(name : String, state : String, msg : String) : PluginResult
      PluginResult.new(
        changed: false,
        failed: true,
        msg: msg,
        name: name,
        params: @params["params"]? || "",
        state: state,
      )
    end

    # Real modprobe.py exits every success path through
    # `module.exit_json(**modprobe.result)` where result is the
    # fixed-shape dict {"changed", "name", "params", "state"} (its
    # `result` property) - no msg key on any success exit, and the same
    # order whether the module was already loaded, loaded/unloaded for
    # real, or would be in check mode. Live-verified against
    # ansible-core 2.19.11 (already-loaded path).
    private def modprobe_result(changed : Bool, name : String, state : String) : PluginResult
      params = @params["params"]? || ""
      PluginResult.new(
        changed: changed,
        failed: false,
        name: name,
        params: params,
        state: state,
        key_order: ["changed", "name", "params", "state"],
      )
    end

    # Real modprobe.py's module_loaded(): scans /proc/modules for
    # "<name_> " (dash-normalized), then falls back to scanning
    # /lib/modules/$(uname -r)/modules.builtin for lines ending in
    # "/<name>.ko" (builtin modules count as loaded). Any OSError in
    # that sequence - typically a container without modules.builtin -
    # is an UNCAUGHT Python exception Ansible surfaces as the
    # task failure "[Errno 2] No such file or directory: '...'", NOT
    # a clean yes/no. Returns the boolean, or the formatted OSError
    # text to fail the task with.
    private def module_loaded(name : String) : Bool | String
      path = "/proc/modules"
      begin
        module_name = "#{name.gsub('-', '_')} "
        is_loaded = false
        File.each_line(path) do |line|
          if line.starts_with?(module_name)
            is_loaded = true
            break
          end
        end
        return true if is_loaded

        module_file = "/#{name}.ko"
        # Probe path overridable solely so the regression test can point
        # it at a spec scratch path - hosts that DO ship modules.builtin
        # otherwise never reach the OSError branch (same pattern as
        # selinux's own probe-path override). Unset env = the real
        # module's path.
        path = ENV["KRIKRI_MODPROBE_MODULES_BUILTIN"]? || "/lib/modules/#{kernel_release}/modules.builtin"
        File.each_line(path) do |line|
          return true if line.rstrip.ends_with?(module_file)
        end
        false
      rescue e : File::Error
        os_error_text(e, path)
      end
    end

    private def kernel_release : String
      File.read("/proc/sys/kernel/osrelease").chomp
    end

    # Formats the Errno the way Python's str(OSError) does - that text
    # is exactly what Ansible surfaces when module_loaded()'s file
    # access fails.
    private def os_error_text(e : File::Error, path : String) : String
      errno = e.os_error.try(&.value)
      case errno
      when  2 then "[Errno 2] No such file or directory: '#{path}'"
      when 13 then "[Errno 13] Permission denied: '#{path}'"
      else         "[Errno #{errno}] #{e.message}"
      end
    end

    # Directories searched beyond $PATH for the modprobe binary.
    # Ansible's get_bin_path searches the module process's PATH only,
    # but a non-login shell's PATH routinely lacks /sbin//usr/sbin
    # (where modprobe lives) - the same reason ServicePlugin searches
    # these. Listed in the not-found message, mirroring Ansible's
    # "in paths: ...".
    EXTRA_BIN_DIRS = %w[/sbin /usr/sbin /bin /usr/bin]

    @modprobe_searched_paths = ""

    # Resolves the modprobe binary the way Ansible's
    # get_bin_path(modprobe, required=True) does - through the shell so
    # it works for both local and SSH connections - recording the
    # searched directories for the failure message. Returns nil when no
    # executable is found anywhere.
    private def find_modprobe_binary : String?
      found, searched = PluginHelpers::GetBinPath.find(
        ->(cmd : String) { remote_exec(cmd) }, "modprobe", extra_dirs: EXTRA_BIN_DIRS)
      @modprobe_searched_paths = searched
      found
    end

    # Real modprobe.py's failure exits (load_module/unload_module) are
    # fail_json(msg=err, rc=rc, stdout=out, stderr=err, **self.result)
    # (modprobe.py:125/283): msg is the named parameter of fail_json, so
    # the kwargs dict is rc/stdout/stderr + the result property's
    # changed/name/params/state, then basic.py's kwargs.update appends
    # failed and msg; the controller derives stdout_lines/stderr_lines
    # after that and the exception lands last (round 992001 kop_kernel
    # capture). The *_lines are emitted wire-side so they keep this
    # position - register_result's re-derivation overwrites them in place.
    private def modprobe_failure(rc : Int32, stdout : String, stderr : String, name : String, state : String) : PluginResult
      params = @params["params"]? || ""
      PluginResult.new(
        changed: false,
        failed: true,
        msg: stderr,
        rc: rc,
        stdout: stdout,
        stderr: stderr,
        name: name,
        params: params,
        state: state,
        stdout_lines: python_splitlines(stdout),
        stderr_lines: python_splitlines(stderr),
        key_order: ["rc", "stdout", "stderr", "changed", "name", "params", "state", "failed", "msg", "stdout_lines", "stderr_lines", "exception"],
      )
    end

    # Python str.splitlines for the common line endings (modprobe stderr
    # is "...\n"-terminated, so the trailing newline yields no empty
    # trailing element).
    private def python_splitlines(value : String) : Array(String)
      lines = [] of String
      start = 0
      i = 0
      while i < value.size
        case value[i]
        when '\n'
          lines << value[start...i]
          i += 1
          start = i
        when '\r'
          lines << value[start...i]
          i += value[i + 1]? == '\n' ? 2 : 1
          start = i
        else
          i += 1
        end
      end
      lines << value[start..] if start < value.size
      lines
    end

    # Real modprobe.py runs the SAME command in check mode, with modprobe's
    # dry-run flag (`-n`) added - check mode is not a "report a change and
    # skip the work" shortcut there. load_module()'s command is
    # `[modprobe_bin] (+ "-n") + [name] + shlex.split(params)` and its
    # non-zero rc fails the task exactly as it does for real, so a host
    # where modprobe refuses the load (`Module <name> not found in
    # directory ...`, a bad params token, no permission) fails in check mode
    # too; krikri used to return `changed` without running anything.
    private def ensure_loaded(modprobe_path : String, name : String, loaded : Bool, check_mode : Bool) : PluginResult
      return modprobe_result(false, name, "present") if loaded

      result = remote_exec(PluginHelpers::ModprobeCommand.load_command(modprobe_path, name, @params["params"]?, check_mode))
      unless result[:exit_code] == 0
        return modprobe_failure(result[:exit_code], result[:stdout].to_s, result[:stderr].to_s, name, "present")
      end

      modprobe_result(true, name, "present")
    end

    # Same for unload_module(): `[modprobe_bin, "-r", name] (+ "-n")`, its
    # non-zero rc failing the task. This is the path issue #2277 came in on:
    # module_loaded() counts a module listed in modules.builtin as loaded,
    # and `modprobe -r -n` on one of those exits 1 with `modprobe: FATAL:
    # Module <name> is builtin.`, which real ansible reports as a fatal task
    # in check mode while krikri answered `changed`.
    private def ensure_unloaded(modprobe_path : String, name : String, loaded : Bool, check_mode : Bool) : PluginResult
      return modprobe_result(false, name, "absent") unless loaded

      result = remote_exec(PluginHelpers::ModprobeCommand.unload_command(modprobe_path, name, check_mode))
      unless result[:exit_code] == 0
        return modprobe_failure(result[:exit_code], result[:stdout].to_s, result[:stderr].to_s, name, "absent")
      end

      modprobe_result(true, name, "absent")
    end
  end
end

# Plugin entry point
input = STDIN.gets_to_end
config = JSON.parse(input)

plugin = Krikri::ModprobePlugin.new(config)
plugin.run
