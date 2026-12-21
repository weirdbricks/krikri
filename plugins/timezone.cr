#!/usr/bin/env crystal

# timezone module (community.general.timezone) - sets the system timezone.
#
# Real community.general.timezone 12.5.0's AnsibleModule surface
# (argument_spec: hwclock type=str choices local/UTC alias rtc, name
# type=str; required_one_of hwclock/name): choices first, then
# required_one_of ("one of the following is required: hwclock, name"),
# then unsupported params - all in module init, before Timezone.__new__
# picks a backend.
#
# Backend selection reproduces Timezone.__new__ on Linux: probe
# `timedatectl` (get_bin_path + run rc==0); usable -> SystemdTimezone
# (`timedatectl status` scrape / `timedatectl set-timezone` /
# `set-local-rtc`), otherwise NosystemdTimezone. The nosystemd backend is
# what the podman-diff harness containers (bookworm-slim, no systemd)
# actually exercise: edit /etc/timezone's first matching line (deleting
# extras), `ln -sf` the zoneinfo file over /etc/localtime,
# `dpkg-reconfigure --frontend noninteractive tzdata` on Debian
# (dpkg-reconfigure present), else the Alpine/Gentoo or RHEL/SUSE
# branches. 12.5.0 resolves hwclock unconditionally in NosystemdTimezone
# init (after the zone check and cp, before dpkg-reconfigure/ln), so even
# a name-only task fails on a host without hwclock.
#
# Both backends verify the planned zone exists as
# /usr/share/zoneinfo/<name> at init, failing with Ansible's wrapped abort
# format ("Error message:" / "Other message(s):" lines), and `changed` is
# Ansible's own before!=after comparison of EVERY planned key - so a name
# that was already current reports changed: false and no command runs at
# all (Ansible skips the change in that case entirely).

require "json"
require "../src/krikri/base_plugin"
require "../src/krikri/plugin_helpers/ansible_arg_validation"
require "../src/krikri/plugin_helpers/bool_conversion"
require "../src/krikri/plugin_helpers/get_bin_path"
require "../src/krikri/plugin_helpers/run_command_failure"

module Krikri
  class TimezonePlugin < BasePlugin
    include PluginHelpers::AnsibleArgValidation

    # Real community.general.timezone's argument_spec, insertion order.
    SPEC = {
      "hwclock" => %w[rtc],
      "name"    => [] of String,
    }

    HWCLOCK_CHOICES = %w[local UTC]

    # Raised by abort(): fail_json with the error wrapped under an
    # "Error message:" header, appending everything the backend already
    # logged under "Other message(s):".
    class TimezoneAbortError < Exception
    end

    # Timezone.__new__/init get_bin_path(required=True) failure: plain
    # fail_json, no abort() wrapper.
    class TimezoneMissingBinary < Exception
      getter name : String

      def initialize(@name : String)
        super(@name)
      end
    end

    # module.boolean() rejection: fail_json with the TypeError text alone.
    class TimezoneBooleanError < Exception
    end

    # An uncaught Python exception inside the module (a status scrape
    # whose regex matched nothing raises AttributeError on None.group()).
    class TimezoneCrash < Exception
    end

    # run_command(check_rc=True) failure: fail_json exits immediately with
    # basic.py's run_command result shape (cmd/rc/stdout/stderr/msg and
    # the derived *_lines), never Timezone.abort's wrapper.
    class TimezoneCommandFailure < Exception
      getter result : PluginResult

      def initialize(@result : PluginResult)
        super(@result.msg)
      end
    end

    @check_mode : Bool
    @msg = [] of String
    @bins = Hash(String, String).new
    @searched_paths = ""
    @name_conf = "/etc/timezone"
    @hwclock_conf = "/etc/default/rcS"
    @name_regex = /^([^\s]+)/
    @name_format = "%s\n"
    @update_timezone = [] of Array(String)
    @status_cache = {} of Symbol => String
    @alias_warnings = [] of String

    def initialize(config : JSON::Any)
      super(config)
      @check_mode = true?(@params["_ansible_check_mode"]?)
      # AnsibleModule._handle_aliases: `rtc` overwrites `hwclock` whatever
      # the task also spelled there, and warns when both were supplied.
      # Decide the warning from the task's own keys before resolution adds
      # the canonical key for an alias-only spelling.
      if @params.has_key?("hwclock") && @params.has_key?("rtc")
        @alias_warnings << "Both option hwclock and its alias rtc are set."
      end
      resolve_param_aliases!(SPEC)
    end

    def finalize_result(result : PluginResult) : PluginResult
      result = super
      return result if @alias_warnings.empty? || ModuleCrashWording.crash_msg?(result.msg)
      existing = result.extra["warnings"]?.try(&.as_a?) || [] of JSON::Any
      result.extra["warnings"] = JSON::Any.new(
        @alias_warnings.map { |text| JSON::Any.new(text) } + existing.to_a)
      result
    end

    def execute : PluginResult # ameba:disable Metrics/CyclomaticComplexity
      if error = validate_params
        return error
      end

      # planned: only params actually passed and non-None (real __init__
      # skips None values), in argument_spec insertion order.
      planned = {} of String => String
      if @params.has_key?("hwclock") && !explicit_null_param?("hwclock")
        planned["hwclock"] = @params["hwclock"]
      end
      if @params.has_key?("name") && !explicit_null_param?("name")
        planned["name"] = @params["name"]
      end

      systemd_backend = pick_backend
      init_backend(planned, systemd_backend)

      before = planned.keys.to_h { |key| {key, get_value(key, systemd_backend, planned[key], :before)} }

      after, apply_error = apply_changes(planned, systemd_backend, before)
      return apply_error if apply_error

      changed = before != after
      # Ansible 2.19.11 registered timezone result (live-verified): changed,
      # diff, failed - the module's exit_json passes changed itself, so
      # only failed is backfilled at the tail. msg is krikri-only.
      PluginResult.new(
        changed: changed,
        failed: false,
        msg: @msg.empty? ? "" : @msg.join("\n"),
        diff: generate_attribute_diff(before, after),
        key_order: ["changed", "diff"],
      )
    rescue ex : TimezoneAbortError
      fail_result(ex.message || "")
    rescue ex : TimezoneMissingBinary
      PluginResult.new(changed: false, failed: true,
        msg: PluginHelpers::GetBinPath.missing_executable_error(ex.name, @searched_paths))
    rescue ex : TimezoneBooleanError
      PluginResult.new(changed: false, failed: true, msg: ex.message || "")
    rescue ex : TimezoneCommandFailure
      ex.result
    rescue ex : TimezoneCrash
      PluginResult.module_crash(ex.message || "timezone module error")
    end

    private def validate_params : PluginResult?
      if @params.has_key?("hwclock")
        raw = explicit_null_param?("hwclock") ? "None" : @params["hwclock"]
        unless HWCLOCK_CHOICES.includes?(raw)
          return choices_error("hwclock", HWCLOCK_CHOICES, raw)
        end
      end

      unless @params.has_key?("hwclock") || @params.has_key?("name")
        return required_one_of_error(["hwclock", "name"])
      end

      if unsupported = unsupported_param_keys(@params, SPEC)
        unless unsupported.empty?
          return unsupported_params_error("community.general.timezone", unsupported, SPEC)
        end
      end

      nil
    end

    private def fail_result(error_msg : String) : PluginResult
      lines = ["Error message:", error_msg]
      unless @msg.empty?
        lines << "Other message(s):"
        lines.concat(@msg)
      end
      PluginResult.new(changed: false, failed: true, msg: lines.join("\n"))
    end

    # Timezone.__new__ on Linux: timedatectl found AND usable -> systemd.
    # The usability probe is run_command WITHOUT check_rc (a failing
    # timedatectl just means "not usable").
    private def pick_backend : Bool
      resolve_binaries
      return false if @bins["timedatectl"].empty?
      remote_exec(Shell.quote_arg(@bins["timedatectl"]))[:exit_code] == 0
    end

    private def resolve_binaries : Nil
      found, searched = PluginHelpers::GetBinPath.find_many(
        ->(cmd : String) { remote_exec(cmd) },
        %w[timedatectl cp hwclock dpkg-reconfigure ln tzdata-update setup-timezone])
      found.each { |name, path| @bins[name] = path }
      @searched_paths = searched
    end

    # Backend init, in Ansible's own order. NosystemdTimezone.__init__
    # verifies the planned zone FIRST, then resolves cp (only for a
    # planned name), then hwclock ALWAYS (12.5.0), then the
    # distribution-specific wiring (dpkg-reconfigure -> ln, Alpine ->
    # setup-timezone, RHEL/SUSE -> tzdata-update + config read).
    # SystemdTimezone.__init__ resolves timedatectl (already probed) and
    # only then verifies the zone.
    private def init_backend(planned : Hash(String, String), systemd_backend : Bool) : Nil # ameba:disable Metrics/CyclomaticComplexity
      if systemd_backend
        verify_timezone(planned["name"]) if planned.has_key?("name")
        return
      end

      tzfile = ""
      if planned.has_key?("name")
        verify_timezone(planned["name"])
        tzfile = "/usr/share/zoneinfo/#{planned["name"]}"
        cp = required_bin("cp")
        @update_timezone = [[cp, "--remove-destination", tzfile, "/etc/localtime"]]
      end
      required_bin("hwclock")

      distribution = distribution_name
      dpkg_reconfigure = @bins["dpkg-reconfigure"]
      if !dpkg_reconfigure.empty?
        @name_conf = "/etc/timezone"
        @hwclock_conf = "/etc/default/rcS"
        @name_regex = /^([^\s]+)/
        @name_format = "%s\n"
        if planned.has_key?("name")
          ln = required_bin("ln")
          @update_timezone = [
            [ln, "-sf", tzfile, "/etc/localtime"],
            [dpkg_reconfigure, "--frontend", "noninteractive", "tzdata"],
          ]
        end
      elsif distribution == "Alpine" || distribution == "Gentoo"
        @name_conf = "/etc/timezone"
        @hwclock_conf = "/etc/conf.d/hwclock"
        @name_regex = /^([^\s]+)/
        @name_format = "%s\n"
        if distribution == "Alpine" && planned.has_key?("name")
          setup = required_bin("setup-timezone")
          @update_timezone = [[setup, "-z", planned["name"]]]
        end
      else
        tzdata_update = @bins["tzdata-update"]
        if !tzdata_update.empty? && !File.symlink?("/etc/localtime")
          @update_timezone = [[tzdata_update]]
        end
        @name_conf = "/etc/sysconfig/clock"
        @hwclock_conf = "/etc/sysconfig/clock"
        sysconfig_clock = begin
          File.read(@name_conf)
        rescue File::NotFoundError
          nil
        rescue File::Error
          raise TimezoneAbortError.new(%(could not read configuration file "#{@name_conf}"))
        end
        if sysconfig_clock
          if sysconfig_clock =~ /^TIMEZONE\s*=/m
            @name_regex = /^TIMEZONE\s*=\s*"?([^"\s]+)"?/
            @name_format = "TIMEZONE=\"%s\"\n"
          else
            @name_regex = /^ZONE\s*=\s*"?([^"\s]+)"?/
            @name_format = "ZONE=\"%s\"\n"
          end
        elsif distribution == "SuSE"
          @name_regex = /^TIMEZONE\s*=\s*"?([^"\s]+)"?/
          @name_format = "TIMEZONE=\"%s\"\n"
        else
          @name_regex = /^ZONE\s*=\s*"?([^"\s]+)"?/
          @name_format = "ZONE=\"%s\"\n"
        end
      end
    end

    private def required_bin(name : String) : String
      path = @bins[name]
      raise TimezoneMissingBinary.new(name) if path.empty?
      path
    end

    # Real get_distribution(): distro.id().capitalize(), with amzn/rhel
    # mapped and an empty id becoming OtherLinux.
    private def distribution_name : String
      id = ""
      ["/etc/os-release", "/usr/lib/os-release"].each do |path|
        content = begin
          File.read(path)
        rescue File::Error
          nil
        end
        next unless content
        content.each_line do |line|
          if match = line.match(/^ID=(.*)$/)
            id = match[1].strip.strip('"')
            break
          end
        end
        break unless id.empty?
      end
      return "OtherLinux" if id.empty?
      distribution = id.capitalize
      distribution = "Amazon" if distribution == "Amzn"
      distribution = "Redhat" if distribution == "Rhel"
      distribution
    end

    # _verify_timezone: the planned zone must exist as a zoneinfo FILE.
    private def verify_timezone(tz : String) : Nil
      tzfile = "/usr/share/zoneinfo/#{tz}"
      rc = remote_exec("[ -f #{Shell.single_quote(tzfile)} ] && echo y || echo n")
      if rc[:stdout].to_s.strip == "n"
        raise TimezoneAbortError.new(%(given timezone "#{tz}" is not available))
      end
    end

    private def apply_changes(planned : Hash(String, String), systemd_backend : Bool, before : Hash(String, String)) : {Hash(String, String), PluginResult?}
      if @check_mode
        return {planned.dup, nil}
      end

      planned.each do |key, value|
        set_value(key, value, systemd_backend) if before[key] != value
      end

      @status_cache.clear
      after = planned.keys.to_h { |key| {key, get_value(key, systemd_backend, planned[key], :after)} }
      if after != planned
        raise TimezoneAbortError.new(
          "still not desired state, though changes have made - planned: #{python_dict_repr(planned)}, after: #{python_dict_repr(after)}")
      end
      {after, nil}
    end

    private def python_dict_repr(values : Hash(String, String)) : String
      "{" + values.map { |key, value| "#{python_string_repr(key)}: #{python_string_repr(value)}" }.join(", ") + "}"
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

    # Real SystemdTimezone.get / NosystemdTimezone.get, dispatched on the
    # chosen backend; *phase* is :before or :after (only the nosystemd
    # name lookup's missing-key wording depends on it, and the systemd
    # status cache is per phase).
    private def get_value(key : String, systemd_backend : Bool, planned_value : String, phase : Symbol) : String
      if systemd_backend
        status = systemd_status(phase)
        if key == "name"
          match = status.match(/^\s*Time ?zone\s*:\s*(\S+)/m)
          raise TimezoneCrash.new("'NoneType' object has no attribute 'group'") unless match
          match[1]
        else
          match = status.match(/^\s*RTC in local TZ\s*:\s*(\S+)/m)
          raise TimezoneCrash.new("'NoneType' object has no attribute 'group'") unless match
          module_boolean(match[1]) ? "local" : "UTC"
        end
      elsif key == "name"
        get_name_from_config(planned_value, phase)
      else
        get_hwclock_from_config(planned_value, phase)
      end
    end

    private def systemd_status(phase : Symbol) : String
      if cached = @status_cache[phase]?
        return cached
      end
      argv = [@bins["timedatectl"], "status"]
      result = remote_exec(argv.map { |arg| Shell.quote_arg(arg) }.join(' '))
      if result[:exit_code] != 0
        raise TimezoneCommandFailure.new(PluginHelpers::RunCommandFailure.nonzero_exit(
          PluginHelpers::RunCommandFailure.clean_args(argv),
          result[:exit_code], result[:stdout], result[:stderr]))
      end
      @status_cache[phase] = result[:stdout]
    end

    # module.boolean(): strict convert_bool.boolean(); invalid text fails
    # through module.boolean's fail_json(msg=TypeError text).
    private def module_boolean(value : String) : Bool
      normalized = value.strip.downcase
      return true if PluginHelpers::BoolConversion::TRUE_STRINGS.includes?(normalized)
      return false if PluginHelpers::BoolConversion::FALSE_STRINGS.includes?(normalized)
      raise TimezoneBooleanError.new(PluginHelpers::BoolConversion.detail(value))
    end

    # _get_value_from_config's read: ENOENT reads as missing (caller maps
    # per key/phase), any other OSError aborts with the read wording.
    # Python's text-mode open translates universal newlines on read.
    private def read_config_checked(path : String, key : String) : String?
      File.read(path).gsub("\r\n", "\n").gsub("\r", "\n")
    rescue File::NotFoundError
      nil
    rescue File::Error
      raise TimezoneAbortError.new(%(tried to configure #{key} using a file "#{path}", but could not read it))
    end

    # Real NosystemdTimezone.get(key="name").
    private def get_name_from_config(planned : String, phase : Symbol) : String
      content = read_config_checked(@name_conf, "name")
      return "n/a" if content.nil?
      match = content.match(@name_regex)
      unless match
        return "n/a" if phase == :before
        raise TimezoneAbortError.new(
          %(tried to configure name using a file "#{@name_conf}", but could not find a valid value in it))
      end
      value = match[1]
      return value unless value == planned

      if File.symlink?("/etc/localtime")
        if File.exists?("/etc/localtime")
          path = File.readlink("/etc/localtime")
          link_match = path.match(/(?:\/(?:usr\/share|etc)\/zoneinfo\/)(.+)/m)
          if link_match
            link_tz = link_match[1]
            return link_tz == planned ? value : link_tz
          end
          return "n/a"
        end
        return "n/a"
      end

      begin
        zone = File.read("/usr/share/zoneinfo/#{planned}")
        current = File.read("/etc/localtime")
        return current == zone ? value : "n/a"
      rescue File::Error
        return "n/a"
      end
    end

    # Real NosystemdTimezone.get(key="hwclock").
    private def get_hwclock_from_config(planned : String, phase : Symbol) : String
      content = read_config_checked(@hwclock_conf, "hwclock")
      return "n/a" if content.nil?
      match = content.match(/^UTC\s*=\s*(\S+)/m)
      return "n/a" unless match
      value = module_boolean(match[1]) ? "UTC" : "local"
      return value unless value == planned

      adj = read_config_checked("/etc/adjtime", "adjtime")
      return "UTC" if adj.nil?
      if adj_match = adj.match(/^(UTC|LOCAL)$/m)
        adj_match[1] == "UTC" ? "UTC" : "local"
      else
        "UTC"
      end
    end

    private def set_value(key : String, value : String, systemd_backend : Bool) : Nil
      if systemd_backend
        subcmd = key == "name" ? "set-timezone" : "set-local-rtc"
        arg = key == "hwclock" ? (value == "local" ? "yes" : "no") : value
        run_checked_argv([@bins["timedatectl"], subcmd, arg], log: true)
      elsif key == "name"
        set_timezone_nosystemd(value)
      else
        set_hwclock_nosystemd(value)
      end
    end

    private def set_timezone_nosystemd(value : String) : Nil
      new_line = @name_format.gsub("%s", value)
      edit_config_file(@name_conf, @name_regex, new_line, "name")
      @update_timezone.each do |argv|
        run_checked_argv(argv)
      end
    end

    private def set_hwclock_nosystemd(value : String) : Nil
      utc = value == "local" ? "no" : "yes"
      option = value == "local" ? "--localtime" : "--utc"
      edit_config_file(@hwclock_conf, /^UTC\s*=/, "UTC=#{utc}\n", "hwclock")
      run_checked_argv([@bins["hwclock"], "--systohc", option], log: true)
    end

    # Real execute(*commands, log=...): run_command(argv, check_rc=True);
    # on success (and only then, when log) append "executed `argv`" with
    # the arguments unquoted, exactly like Python's ' '.join(commands).
    private def run_checked_argv(argv : Array(String), log : Bool = false) : Nil
      result = remote_exec(argv.map { |arg| Shell.quote_arg(arg) }.join(' '))
      if result[:exit_code] != 0
        raise TimezoneCommandFailure.new(PluginHelpers::RunCommandFailure.nonzero_exit(
          PluginHelpers::RunCommandFailure.clean_args(argv),
          result[:exit_code], result[:stdout], result[:stderr]))
      end
      @msg << "executed `#{argv.join(" ")}`" if log
    end

    # Real _edit_file: replace the FIRST matched line, delete any other
    # matches, insert at the first match's index (0 when nothing
    # matched), report "Added 1 line and deleted N line(s)", preserving
    # whether the last existing line had a trailing newline (Python
    # readlines/writelines round-trip).
    private def edit_config_file(path : String, pattern : Regex, new_line : String, key : String) : Nil
      raw = read_config_checked(path, key)
      lines = raw ? split_keepends(raw) : [] of String
      matched = [] of Int32
      lines.each_with_index do |line, index|
        matched << index if line =~ pattern
      end
      insert_at = matched.first? || 0
      matched.reverse_each { |index| lines.delete_at(index) }
      lines.insert(insert_at, new_line)
      begin
        File.write(path, lines.join)
      rescue File::Error
        raise TimezoneAbortError.new(%(tried to configure #{key} using a file "#{path}", but could not write to it))
      end
      @msg << "Added 1 line and deleted #{matched.size} line(s) on #{path}"
    end

    # Python's universal-newline readlines(keepends) after the newline
    # translation open() performs on read.
    private def split_keepends(raw : String) : Array(String)
      content = raw.gsub("\r\n", "\n").gsub("\r", "\n")
      lines = [] of String
      builder = String::Builder.new
      content.each_char do |char|
        builder << char
        if char == '\n'
          lines << builder.to_s
          builder = String::Builder.new
        end
      end
      tail = builder.to_s
      lines << tail unless tail.empty?
      lines
    end
  end
end

input = STDIN.gets_to_end
config = JSON.parse(input)
plugin = Krikri::TimezonePlugin.new(config)
plugin.run
