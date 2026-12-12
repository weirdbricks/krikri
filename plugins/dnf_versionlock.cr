#!/usr/bin/env crystal

require "json"
require "../src/krikri/base_plugin"
require "../src/krikri/plugin_helpers/run_command_failure"

module Krikri
  # dnf_versionlock plugin - locks/excludes/unlocks package versions via
  # the `dnf versionlock` plugin. Compatible with (a subset of) Ansible's
  # community.general.dnf_versionlock module. dnf5 is not supported (same
  # as upstream's own documented limitation).
  #
  # Parameters:
  #   name: list (or comma-separated string) of package name specs
  #   raw: bool (default false) - use name: patterns verbatim instead of
  #     resolving to NEVRAs via `dnf repoquery`
  #   state: present (default) / excluded / absent / clean

  # A dnf invocation that ran and exited non-zero. The module passes
  # check_rc=True to run_command, whose fail_json carries the cleaned
  # command line, rc and both streams (plus the _lines splits the display
  # derives) - not a one-line "Command ... failed" summary.
  class DnfVersionlockCommandFailed < Exception
    getter command_line : String
    getter rc : Int32
    getter stdout : String
    getter stderr : String

    def initialize(@command_line : String, @rc : Int32, @stdout : String, @stderr : String)
      super(@stderr.rstrip)
    end
  end

  # A dnf invocation the kernel refused to execute (a text file with the
  # exec bit but no shebang, say). Python's Popen fails it as an OSError
  # with its errno; Crystal's argv spawn falls back to /bin/sh on ENOEXEC
  # instead, so the caller checks the exec up front to reproduce real's
  # "Error executing command." fail_json.
  class DnfVersionlockExecFailed < Exception
    getter exe : String
    getter errno : Int32
    getter command_line : String

    def initialize(@exe : String, @errno : Int32, @command_line : String)
      super(PluginHelpers::RunCommandFailure.exception_text(@exe, @errno))
    end
  end

  # repoquery printed a token the NEVRA regex cannot parse: real
  # fail_jsons the rc/out/err of that same command next to the msg.
  class DnfVersionlockNevraParseError < Exception
    getter rc : Int32
    getter command_out : String
    getter command_err : String

    def initialize(msg : String, @rc : Int32, @command_out : String, @command_err : String)
      super(msg)
    end
  end

  class DnfVersionlockPlugin < BasePlugin
    # Resolved through get_bin_path (see #check_preconditions), not the
    # hardcoded /usr/bin/dnf upstream assigns before overriding it: the
    # module's own DNF_BIN is whatever get_bin_path("dnf") finds on the
    # module process's PATH, and both the commands it runs and the
    # dnf-vs-dnf5 split use that resolved path.
    @dnf_bin : String?
    VERSIONLOCK_CONF = "/etc/dnf/plugins/versionlock.conf"
    # Release and arch are both greedy (.+, not [^.]+): Fedora-family
    # releases contain dots themselves (e.g. "1.fc41"), so only the final
    # dot separates release from arch - same pattern as the upstream
    # module's own NEVRA_RE.
    NEVRA_RE = /^(?<name>.+)-(?<epoch>\d+):(?<version>.+)-(?<release>.+)\.(?<arch>.+)$/

    def execute : PluginResult
      # AnsibleModule's constructor validates state's choices BEFORE
      # main() resolves the dnf binary or runs any semantic option
      # check - so an invalid state fails with the choices message even
      # on a host without dnf (real order: arg-spec validation ->
      # get_bin_path("dnf", required) -> versionlock conf -> option
      # checks).
      state = @params["state"]? || "present"
      unless ["present", "absent", "excluded", "clean"].includes?(state)
        return PluginResult.new(changed: false, failed: true,
          msg: "value of state must be one of: present, absent, excluded, clean, got: #{state}")
      end

      precondition_error = check_preconditions
      return precondition_error if precondition_error

      patterns = parse_names
      raw = true?(@params["raw"]?)
      check_mode = true?(@params["_ansible_check_mode"]?)

      param_error = validate_state_params(state, patterns)
      return param_error if param_error

      apply_and_report(state, patterns, raw, check_mode)
    end

    # The module body after its option checks: read the locklist, apply
    # the state, and build real's exit_json dict - or one of run_command's
    # fail_json shapes when a dnf invocation went wrong.
    private def apply_and_report(state : String, patterns : Array(String), raw : Bool, check_mode : Bool) : PluginResult
      locklist_pre = get_package_list
      result = apply_state(state, patterns, locklist_pre, raw, check_mode)
      return result if result.is_a?(PluginResult)
      specs_toadd, specs_todelete, msg = result

      changed = !specs_toadd.empty? || !specs_todelete.empty?

      # Ansible's response dict is built as changed/msg/locklist_pre/
      # specs_toadd/specs_todelete, with locklist_post appended LAST
      # (only then does the module exit) - so the post-locklist belongs
      # after the specs lists, not next to the pre-locklist. In check
      # mode it is appended only for state=clean (the module's own
      # `if state == "clean"` branch); every other check-mode result
      # has no locklist_post key at all.
      response = PluginResult.new(
        changed: changed,
        failed: false,
        msg: msg,
        include_empty_msg: true,
        locklist_pre: locklist_pre,
        specs_toadd: specs_toadd,
        specs_todelete: specs_todelete,
        key_order: %w[changed msg locklist_pre specs_toadd specs_todelete locklist_post],
      )
      unless check_mode && state != "clean"
        locklist_post = check_mode ? [] of String : get_package_list
        response.extra["locklist_post"] = JSON::Any.new(locklist_post.map { |entry| JSON::Any.new(entry) })
      end
      response
    rescue e : DnfVersionlockExecFailed
      PluginHelpers::RunCommandFailure.exec_failure(e.exe, e.errno, e.command_line)
    rescue e : DnfVersionlockCommandFailed
      PluginHelpers::RunCommandFailure.nonzero_exit(e.command_line, e.rc, e.stdout, e.stderr)
    rescue e : DnfVersionlockNevraParseError
      PluginResult.new(changed: false, failed: true, msg: e.message || "",
        rc: e.rc, out: e.command_out, err: e.command_err)
    end

    private def apply_state(state : String, patterns : Array(String), locklist_pre : Array(String),
                            raw : Bool, check_mode : Bool) : {Array(String), Array(String), String} | PluginResult
      case state
      when "present", "excluded"
        add_or_exclude(state, patterns, locklist_pre, raw, check_mode)
      when "absent"
        remove(patterns, locklist_pre, raw, check_mode)
      when "clean"
        clean(locklist_pre, raw, check_mode)
      else
        PluginResult.new(changed: false, failed: true, msg: "state must be one of present/excluded/absent/clean, got '#{state}'")
      end
    end

    private def check_preconditions : PluginResult?
      if resolved = find_required_binary("dnf")
        @dnf_bin = resolved
      else
        return PluginResult.new(changed: false, failed: true,
          msg: PluginHelpers::GetBinPath.missing_executable_error("dnf", @bin_searched_paths))
      end
      # dnf5 keeps its locklist elsewhere and never reads the dnf4 plugin
      # config, so the missing-conf failure only applies to dnf4 hosts
      # (same gate as upstream's own main()).
      if !dnf5? && !File.exists?(versionlock_conf)
        return PluginResult.new(changed: false, failed: true, msg: "plugin versionlock is required")
      end
      nil
    end

    # The config real hardcodes. A test (or a fake-dnf probe on a non-dnf
    # host) cannot create /etc/dnf/plugins/versionlock.conf, so this
    # dev-time override - same shape as modprobe's
    # KRIKRI_MODPROBE_MODULES_LOAD_DIR - lets the suite point the gate at
    # a fixture; unset, the module's own path is used.
    private def versionlock_conf : String
      ENV["KRIKRI_DNF_VERSIONLOCK_CONF"]? || VERSIONLOCK_CONF
    end

    private def dnf5? : Bool
      File.realpath(dnf_bin) == "/usr/bin/dnf5"
    end

    private def dnf_bin : String
      @dnf_bin || raise "dnf binary resolved after check_preconditions"
    end

    private def validate_state_params(state : String, patterns : Array(String)) : PluginResult?
      if state == "clean" && !patterns.empty?
        return PluginResult.new(changed: false, failed: true, msg: "clean state is incompatible with a name list")
      end
      if state != "clean" && patterns.empty?
        return PluginResult.new(changed: false, failed: true, msg: "name list is required for #{state} state")
      end
      nil
    end

    private def add_or_exclude(state : String, patterns : Array(String), locklist_pre : Array(String), raw : Bool, check_mode : Bool) : {Array(String), Array(String), String}
      specs_toadd = [] of String

      if raw
        patterns.each do |pattern|
          entry = state == "present" ? pattern : "!#{pattern}"
          specs_toadd << pattern unless locklist_pre.includes?(entry)
        end
      else
        available = get_packages(patterns, only_installed: false)
        installed = get_packages(patterns, only_installed: true)
        installed.each { |name, evrs| available[name] = evrs }

        available.each do |name, evrs|
          evrs.each do |evr|
            locklist_entry = "#{name}-#{evr}.*"
            entry = state == "present" ? locklist_entry : "!#{locklist_entry}"
            specs_toadd << locklist_entry unless locklist_pre.includes?(entry)
          end
        end
      end

      msg = ""
      if !specs_toadd.empty? && !check_mode
        cmd = state == "present" ? "add" : "exclude"
        msg = do_versionlock(cmd, specs_toadd, raw)
      end

      {specs_toadd, [] of String, msg}
    end

    private def remove(patterns : Array(String), locklist_pre : Array(String), raw : Bool, check_mode : Bool) : {Array(String), Array(String), String}
      specs_todelete = [] of String

      if raw
        patterns.each { |pattern| specs_todelete << pattern if locklist_pre.includes?(pattern) }
      else
        patterns.each do |pattern|
          locklist_pre.each { |entry| specs_todelete << pattern if nevra_match(entry, pattern) }
        end
      end

      msg = ""
      msg = do_versionlock("delete", specs_todelete, raw) if !specs_todelete.empty? && !check_mode

      {[] of String, specs_todelete, msg}
    end

    private def clean(locklist_pre : Array(String), raw : Bool, check_mode : Bool) : {Array(String), Array(String), String}
      specs_todelete = locklist_pre
      msg = ""
      msg = do_versionlock("clear", nil, raw) if !specs_todelete.empty? && !check_mode

      {[] of String, specs_todelete, msg}
    end

    # Matches versionlock's own C(_match) - a locklist entry (its leading
    # `!` stripped) matches a pattern either verbatim or via any of the
    # NEVRA-derived name/name.arch/name-version/etc. shorthands, each
    # checked with fnmatch-style globbing (so a pattern like "bash-0:4.*"
    # matches "bash-0:4.4.20-1.el8_4.*").
    private def nevra_match(entry : String, pattern : String) : Bool
      entry = entry.lstrip('!')
      return true if entry == pattern

      m = NEVRA_RE.match(entry)
      return false unless m

      name = m["name"]
      epoch = m["epoch"]
      version = m["version"]
      release = m["release"]
      arch = m["arch"]

      candidates = [
        name,
        "#{name}.#{arch}",
        "#{name}-#{version}",
        "#{name}-#{version}-#{release}",
        "#{name}-#{epoch}:#{version}",
        "#{name}-#{version}-#{release}.#{arch}",
        "#{name}-#{epoch}:#{version}-#{release}",
        "#{epoch}:#{name}-#{version}-#{release}.#{arch}",
        "#{name}-#{epoch}:#{version}-#{release}.#{arch}",
      ]

      candidates.any? { |candidate| File.match?(pattern, candidate) }
    end

    private def get_packages(patterns : Array(String), only_installed : Bool) : Hash(String, Set(String))
      result = Hash(String, Set(String)).new
      args = ["-q", "repoquery"] + (only_installed ? ["--installed"] : [] of String) + patterns
      repoquery_out = run_dnf_bin(args)

      repoquery_out.split.each do |pkg|
        m = NEVRA_RE.match(pkg)
        # repoquery exited 0 (run_dnf_bin only returns then), so real's
        # fail_json carries that rc with the full stdout and an empty
        # stderr alongside the msg.
        raise DnfVersionlockNevraParseError.new("failed to parse nevra for #{pkg}", 0, repoquery_out, "") unless m
        evr = "#{m["epoch"]}:#{m["version"]}-#{m["release"]}"
        (result[m["name"]] ||= Set(String).new) << evr
      end

      result
    end

    private def get_package_list : Array(String)
      output = run_dnf_bin(["-q", "versionlock", "list"])
      return output.split if !dnf5?

      # dnf5's `versionlock list` prints TOML stanzas ("Package name:",
      # "evr = ..." pairs with leading comment/blank lines) instead of dnf4's
      # one-entry-per-line locklist - re-resolve each stanza's name through
      # repoquery to rebuild dnf4-style "name-evr.*" entries, same as the
      # upstream module's own dnf5 branch.
      package_list = [] of String
      stanza_start = false
      package_name = ""

      output.each_line do |line|
        next if line.starts_with?('#') || line.starts_with?(' ')
        if line.starts_with?("Package name:")
          stanza_start = true
          name = line.split(':', 2)[1].strip
          pkg_name = get_packages([name], only_installed: false)
          package_name = "#{name}-#{pkg_name[name].first}.*"
          package_list << package_name unless package_list.includes?(package_name)
        end
        if line.starts_with?("evr") && stanza_start
          package_list << package_name unless package_list.includes?(package_name)
          stanza_start = false
        end
      end

      package_list
    end

    private def do_versionlock(command : String, patterns : Array(String)? = nil, raw : Bool = false) : String
      raw_flag = raw ? ["--raw"] : [] of String

      if patterns && !patterns.empty?
        patterns.map { |pattern| run_dnf_bin(["-q", "versionlock", command] + raw_flag + [pattern]) }.join("\n")
      else
        run_dnf_bin(["-q", "versionlock", command])
      end
    end

    # run_command with check_rc=True: every argv element (the binary
    # included) goes through os.path.expanduser(os.path.expandvars())
    # before the exec, so a spec like `~/pkg` or `$VAR/pkg` reaches dnf
    # expanded - while the module's own specs lists keep the unexpanded
    # text. A non-zero exit fails with the command's rc/streams, not a
    # one-line summary.
    private def run_dnf_bin(args : Array(String)) : String
      exe = expand_tilde(expand_dollar_vars(dnf_bin))
      expanded = args.map { |arg| expand_tilde(expand_dollar_vars(arg)) }
      command_line = PluginHelpers::RunCommandFailure.clean_args([exe] + expanded)

      if failure = PluginHelpers::RunCommandFailure.exec_check(exe)
        raise DnfVersionlockExecFailed.new(exe, failure[0], command_line)
      end

      output = IO::Memory.new
      errout = IO::Memory.new
      status = Process.run(exe, expanded, output: output, error: errout)
      unless status.success?
        raise DnfVersionlockCommandFailed.new(command_line, status.exit_code, output.to_s, errout.to_s)
      end
      output.to_s
    end

    # AnsibleModule's `name` argument_spec: type=list, elements=str. The
    # wire's own typing (BasePlugin#non_string_param) is the only exact
    # source for a native list: the flat params wire comma-joins lists, so
    # a genuine STRING that happens to spell a JSON list (`name:
    # '["nginx"]'`) is one spec in real ansible, never a parsed list.
    # check_type_list then applies: a list keeps its members (each through
    # check_type_str's elements conversion), a bool/int/float becomes
    # [str(value)], and a plain string is comma-split with NO whitespace
    # trimming - which is also what an explicit "" becomes ([""], a
    # truthy list, so real runs repoquery with an empty argument instead
    # of failing "name list is required").
    private def parse_names : Array(String)
      if native = non_string_param("name")
        case raw = native.raw
        when Array
          return raw.map { |element| name_element(element) }
        when String
          return raw.split(",")
        else
          return [name_element(native)]
        end
      end

      raw = @params["name"]?
      return [] of String unless raw
      raw.split(",")
    end

    # check_type_str for one elements="str" member: None becomes the empty
    # string, bools Python's True/False spelling, and a container keeps
    # Python's repr (real hands repoquery "{'a': 'b'}", not JSON).
    private def name_element(value : JSON::Any) : String
      case raw = value.raw
      when String      then raw
      when Nil         then ""
      when Bool        then raw ? "True" : "False"
      when Int64       then raw.to_s
      when Float64     then raw.to_s
      when Hash, Array then python_repr(raw)
      else                  raw.to_s
      end
    end

    private def python_repr(raw) : String
      case raw
      when JSON::Any
        python_repr(raw.raw)
      when String
        "'" + raw.gsub('\\', "\\\\").gsub('\'', "\\'") + "'"
      when Nil  then "None"
      when Bool then raw ? "True" : "False"
      when Hash
        "{" + raw.map { |key, entry| "#{python_repr(key)}: #{python_repr(entry)}" }.join(", ") + "}"
      when Array
        "[" + raw.map { |entry| python_repr(entry) }.join(", ") + "]"
      else raw.to_s
      end
    end
  end
end

input = STDIN.gets_to_end
config = JSON.parse(input)
plugin = Krikri::DnfVersionlockPlugin.new(config)
plugin.run
