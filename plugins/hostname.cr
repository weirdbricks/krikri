#!/usr/bin/env crystal

# hostname module (ansible.builtin.hostname) - manages the system hostname.
#
# Sets the hostname persistently. Without `use:`, auto-detects exactly
# like Ansible's Hostname dispatch: on Linux, a systemd-managed host
# (systemctl installed AND one of systemd's sd_booted canary directories
# present) uses SystemdStrategy (hostnamectl); otherwise the distribution
# picks the strategy. Debian-family distros use FileStrategy, which reads
# and writes ONLY /etc/hostname and never touches the live kernel hostname
# (its set_current_hostname is a no-op, so the changed decision rests
# entirely on the file's stripped content, with a missing file reading as
# "").
#
# `use:` overrides auto-detection (Ansible's STRATS dict), mapping to
# the same strategy classes Ansible uses:
# - systemd/debian -> SystemdStrategy: hostnamectl. Permanent first
#   (`--pretty --static set-hostname`), then transient (`--transient
#   set-hostname`); both reads (`--transient status`/`--static status`)
#   happen even in check mode; a >64-char name fails at the actual set
#   only (check mode reports would-change regardless, live-verified).
#   Unlike the auto-detect path, an explicitly requested systemd strategy
#   FAILS when hostnamectl is absent (Ansible's get_bin_path,
#   live-verified "Failed to find required executable ..." text) rather
#   than falling back.
# - redhat -> RedHatStrategy: edits only /etc/sysconfig/network's
#   HOSTNAME= line (appends one if absent); no transient hostname, no
#   /etc/hostname, no commands. Fails (even in check mode, even when the
#   name already matches) when the file has no HOSTNAME entry -
#   live-verified "Unable to locate HOSTNAME entry in
#   /etc/sysconfig/network".
# - alpine -> AlpineStrategy: runs `hostname -F /etc/hostname` FIRST (with
#   the file's OLD content - live-verified command order) and only then
#   writes /etc/hostname. Idempotency comes from the file alone.
# - openrc -> OpenRCStrategy: edits /etc/conf.d/hostname's hostname="..."
#   line. A file without a hostname= line crashes Ansible (its
#   get_permanent_hostname returns None and the diff build raises
#   TypeError, live-verified) - replicated as a failure here. A missing
#   file reads as "" and the write path produces a lone "\n" exactly like
#   Ansible (live-verified).
# - generic -> BaseStrategy raises NotImplementedError on the first
#   read, which Ansible's module-crash wrapper renders as the bare
#   "Task failed: Module failed." brief (live-verified) - replicated
#   via PluginResult.module_crash("").
# - freebsd -> FreeBSDStrategy: `hostname` command read/set around the
#   hostname= line of /etc/rc.conf.d/hostname (live-verified order:
#   current set runs before the permanent file write).
# - openbsd -> OpenBSDStrategy: `hostname` command for the current name,
#   /etc/myname file for the permanent one (live-verified).
# - solaris -> SolarisStrategy: permanent read is the svccfg listprop
#   shell command (its absence fails with the shell's rc=127 text,
#   live-verified); sets are `hostname -t name` (current) then
#   `hostname name` (permanent).
#
# Out of scope (deliberately, this is a Linux-only engine): use: values
# macos/macosx/darwin select the Darwin strategy; its scutil lookup
# fails on any Linux host with Ansible's get_bin_path message, which
# is replicated. (A Linux host carrying a scutil binary would diverge
# past that point.)
#
# Idempotent: compares against the hostname per the selected strategy
# (auto path on Debian-family: /etc/hostname's content, not the live
# kernel hostname). Returns ansible_facts
# (ansible_hostname, ansible_nodename, ansible_fqdn, ansible_domain)
# matching Ansible's convention, and - only when the hostname actually
# changes - Ansible's diff, which is a pair of STRINGS rendered by the
# diff callback as a `hostname = old` / `hostname = new` text diff, not
# a before/after attribute map (live-verified: the module builds
# `{'before': 'hostname = %s\n' % name_before, 'after': ...}`).
# name_before is the strategy's CURRENT hostname captured before the
# update, falling back to its PERMANENT one only when the current one
# already equals the requested name (systemd's transient can match while
# its static does not) - live-verified with a shimmed hostnamectl.
#
# Verified against ansible-playbook behavior (not ansible-doc alone):
# - Returns ansible_facts at the result top level, not nested under a
#   separate key.
# - ansible_hostname is the short name (first component before '.').
# - ansible_fqdn is socket.getfqdn() over the LIVE kernel hostname - a
#   forward-then-REVERSE resolution through NSS, not a `hostname -f`
#   forward lookup - falling back to the live kernel hostname itself when
#   the reverse lookup fails, matching CPython's gethostbyaddr error
#   branch (the facts module's own behavior). Reverse-resolving is what
#   makes a role that colocates its hostname on the 127.0.0.1 /etc/hosts
#   line see the same "localhost"-shaped fqdn ansible-playbook reports,
#   instead of the falsely-idempotent short-name echo (issue #585).
# - check_mode reports would-change without executing hostnamectl.

require "json"
require "../src/krikri/base_plugin"
require "../src/krikri/plugin_helpers/getfqdn"

module Krikri
  class HostnamePlugin < BasePlugin
    property? check_mode : Bool

    def initialize(config : JSON::Any)
      super(config)
      @check_mode = true?(@params["_ansible_check_mode"]?)
    end

    # Ansible's STRATS dict, in its own
    # insertion order - used both for choice validation (exact error text)
    # and strategy dispatch.
    private USE_CHOICES = %w[alpine debian freebsd generic macos macosx darwin
      openbsd openrc redhat sles solaris systemd]

    def execute : PluginResult # ameba:disable Metrics/CyclomaticComplexity
      # Required param: name (the desired hostname). Ansible checks
      # required arguments before choice validation (live-verified:
      # name-less + invalid-use fails with the missing-name message).
      # Presence is the KEY's presence: an explicit null counts as
      # given and check_type_str converts it to "" (live-verified:
      # name: null sets the empty hostname in check mode).
      return PluginResult.new(changed: false, failed: true, msg: "missing required arguments: name") unless @params.has_key?("name")

      desired = python_str_param("name")

      unless @params.has_key?("use")
        return auto_detect_strategy(desired)
      end
      use = python_str_param("use")

      case use
      when "systemd", "debian"
        systemd_strategy(desired)
      when "redhat"
        redhat_strategy(desired)
      when "alpine"
        alpine_strategy(desired)
      when "openrc"
        openrc_strategy(desired)
      when "sles"
        file_strategy(desired, "/etc/HOSTNAME")
      when "generic"
        # BaseStrategy.get_permanent_hostname raises NotImplementedError
        # with no message; Ansible's crash wrapper renders that as the
        # bare "Task failed: Module failed." brief (live-verified).
        PluginResult.module_crash("")
      when "macos", "macosx", "darwin"
        # DarwinStrategy.__init__ does get_bin_path('scutil', True) - never
        # present on a Linux host, so Ansible fails with get_bin_path's message
        PluginResult.new(changed: false, failed: true, msg: missing_executable_message("scutil"))
      when "freebsd"
        freebsd_strategy(desired)
      when "openbsd"
        openbsd_strategy(desired)
      when "solaris"
        solaris_strategy(desired)
      else
        PluginResult.new(
          changed: false,
          failed: true,
          msg: "value of use must be one of: #{USE_CHOICES.join(", ")}, got: #{use}",
        )
      end
    end

    # Build the standard ansible hostname facts hash.
    # Matches the facts plugin's gather_hostname output structure exactly:
    # - ansible_hostname: short name (first label before the first '.');
    #   equals the full name when there is no dot.
    # - ansible_nodename:  the name passed in (the system's node name).
    # - ansible_fqdn:      socket.getfqdn() over the LIVE kernel hostname,
    #   NOT the name passed in and NOT `hostname -f`: Ansible builds these
    #   facts AFTER its update (and leaves them at the old live name in
    #   check mode), and the forward-then-reverse resolution is what makes
    #   the /etc/hosts-colocated hostname shape (issue #585) report
    #   "localhost" like real ansible instead of echoing the short name.
    #   Falls back to the live kernel hostname itself when the reverse
    #   lookup yields nothing (CPython's gethostbyaddr error branch).
    # - ansible_domain:    the suffix after the first '.' of the FQDN, or "".
    # Ansible 2.19.11's registered hostname result key order (live-verified
    # via `{{ r.keys() | list | to_json }}` - an unchanged real-mode run
    # against the box's own hostname and a would-change check-mode run,
    # no mutation): changed, name, ansible_facts, [diff], failed - and NO
    # msg key on any success path (Ansible's module never carries one;
    # krikri previously reported "hostname is already X" / "hostname
    # changed ..." msg strings no real success result has). `name` is the
    # module param echo; diff appears only when the hostname would change
    # (check mode) or did. The registered tail failed is the executor
    # backfill.
    private HOSTNAME_SUCCESS_KEY_ORDER = ["changed", "name", "ansible_facts", "diff"]

    # Ansible's check_type_str over the wire param: a native scalar keeps
    # its text ("12345", "True" - the demoted @params already reads that
    # way), an explicit null becomes "" (why execute tests key presence,
    # not the demoted value), and a YAML list/dict becomes Python's
    # str() of the container - the repr with single-quoted strings -
    # where the comma-joined wire would otherwise read "a,b" or JSON
    # (live-verified vs 2.21.6: name: [a, b] echoes "['a', 'b']").
    # A list of plain strings rides the wire indistinguishable from a
    # comma string, so only a list carrying a marked non-string member
    # (see debconf's marked_list_members) or a native container param
    # can be recovered here.
    private def python_str_param(key : String) : String
      return "" if explicit_null_param?(key)
      if native = non_string_param(key)
        return python_repr(native) if native.raw.is_a?(Hash) || native.raw.is_a?(Array)
        return @params[key]
      end
      if members = marked_list_members(key)
        return python_repr(JSON::Any.new(members))
      end
      @params[key]
    end

    # The native members of a parser comma-joined list value, read from
    # the RAW wire - BasePlugin's demotion has already turned the member
    # markers into plain text by the time a plugin sees @params (the
    # same seam debconf uses).
    private def marked_list_members(key : String) : Array(JSON::Any)?
      raw = @config["params"]?.try(&.as_h?).try { |params| params[key]?.try(&.as_s?) }
      Krikri.non_string_list_members(raw)
    end

    # Python's repr() of a container value, for check_type_str's
    # to_native() of a list/dict param: single-quoted strings,
    # True/False/None scalars (the same rules ResultDisplay.python_repr
    # applies, spelled locally because a plugin binary does not carry
    # the controller's display layer).
    private def python_repr(value : JSON::Any) : String
      case raw = value.raw
      when Hash(String, JSON::Any)
        "{#{raw.map { |k, v| "#{python_repr_string(k)}: #{python_repr(v)}" }.join(", ")}}"
      when Array(JSON::Any)
        "[" + raw.map { |v| python_repr(v) }.join(", ") + "]"
      when Nil
        "None"
      when Bool
        raw ? "True" : "False"
      when Int64, Int32, Float64
        raw.to_s
      when String
        Krikri.bigint_digits(raw) || python_repr_string(raw)
      else
        python_repr_string(raw.as(String))
      end
    end

    private def python_repr_string(raw : String) : String
      quote = raw.includes?("'") && !raw.includes?('"') ? '"' : '\''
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

    private def hostname_success(changed : Bool, name : String, name_before : String?) : PluginResult
      # The facts are built HERE, at call time, not precomputed: Ansible
      # reads the live hostname after its update, so the value must be
      # sampled after each strategy's set/write - a precomputed hash kept
      # the stale pre-set name and masked real changes on a role's warm
      # run (issue #585). Check mode returns before any set, so it still
      # reads the old live name, as ansible's check mode does.
      hostname_facts = build_facts(name)
      name_echo = python_str_param("name")
      if before = name_before
        PluginResult.new(changed: changed, failed: false, msg: "",
          ansible_facts: hostname_facts,
          diff: hostname_diff(before, name),
          name: name_echo,
          key_order: HOSTNAME_SUCCESS_KEY_ORDER)
      else
        PluginResult.new(changed: changed, failed: false, msg: "",
          ansible_facts: hostname_facts,
          name: name_echo,
          key_order: HOSTNAME_SUCCESS_KEY_ORDER)
      end
    end

    # Ansible's hostname diff is plain text, not an attribute map: the
    # diff callback unifies these two strings into the familiar
    # `-hostname = old` / `+hostname = new` output.
    private def hostname_diff(before_name : String, name : String) : JSON::Any
      JSON.parse({
        "after"  => "hostname = #{name}\n",
        "before" => "hostname = #{before_name}\n",
      }.to_json)
    end

    private def build_facts(hostname : String) : Hash(String, String)
      dot = hostname.index('.')
      short = dot ? hostname[0...dot] : hostname

      # The fqdn comes from reverse-resolving the LIVE kernel hostname,
      # not the name being set: the file strategies never touch the
      # kernel name, so after their set the live name is still the old
      # one - exactly what ansible's socket.getfqdn() sees there - while
      # forward-resolving the new name would fabricate a value ansible
      # never reports (issue #585).
      fqdn = PluginHelpers::Getfqdn.lookup(System.hostname)
      fqdn = System.hostname if fqdn.empty?

      dot_fqdn = fqdn.index('.')
      domain = dot_fqdn ? fqdn[(dot_fqdn + 1)..] : ""

      {
        "ansible_hostname" => short,
        "ansible_nodename" => hostname,
        "ansible_fqdn"     => fqdn,
        "ansible_domain"   => domain,
      }
    end

    # Auto-detect path (no use: given) - Ansible's Hostname.__init__
    # dispatch: on Linux, a systemd-managed host uses SystemdStrategy;
    # otherwise the distribution subclass decides. Distributions without
    # a dedicated class fail exactly like Ansible's
    # UnimplementedStrategy. Debian-family distros map to FileStrategy,
    # whose reads and writes are /etc/hostname only - so in a container
    # (no systemd, /etc/hostname the only state) the module is idempotent
    # on re-runs and never changes the live kernel hostname.
    private def auto_detect_strategy(name : String) : PluginResult
      return systemd_strategy(name) if systemd_managed?

      distro = detect_distribution
      case distro
      when "debian", "ubuntu", "kali", "parrot", "linuxmint", "devuan",
           "raspbian", "neon", "void", "pop", "kylin", "cumulus-linux",
           "linaro", "uos", "deepin"
        file_strategy(name, "/etc/hostname")
      when "alpine"
        alpine_strategy(name)
      when "gentoo"
        openrc_strategy(name)
      when "redhat", "centos", "anolis", "cloudlinuxserver", "cloudlinux",
           "alinux", "scientific", "oracle", "virtuozzo", "amazon",
           "altlinux", "eurolinux"
        redhat_strategy(name)
      when "sles"
        if sles_version_major.try { |v| v >= 10 && v <= 12 }
          file_strategy(name, "/etc/HOSTNAME")
        else
          unimplemented_failure(distro)
        end
      else
        unimplemented_failure(distro)
      end
    end

    # Ansible's ServiceMgrFactCollector.is_systemd_managed: systemctl
    # must be installed AND one of systemd's own boot-canary directories
    # (sd_booted) must exist.
    private def systemd_managed? : Bool
      probe = remote_exec("command -v systemctl >/dev/null 2>&1")
      return false unless probe[:exit_code] == 0
      %w[/run/systemd/system/ /dev/.run/systemd/ /dev/.systemd/].each do |canary|
        return true if File.exists?(canary)
      end
      false
    end

    # The lowercased os-release ID (Ansible's get_distribution
    # substrate), or nil when the file is absent or has no ID - which
    # Ansible treats as an unknown distribution.
    private def detect_distribution : String?
      return nil unless File.file?("/etc/os-release")
      File.each_line("/etc/os-release") do |line|
        if line.starts_with?("ID=")
          id = line[3..].strip.strip('"').strip('\'').downcase
          return id.empty? ? nil : id
        end
      end
      nil
    end

    private def sles_version_major : Int32?
      return nil unless File.file?("/etc/os-release")
      File.each_line("/etc/os-release") do |line|
        if line.starts_with?("VERSION_ID=")
          value = line["VERSION_ID=".size..].strip.strip('"')
          return value.to_i?(prefix: true)
        end
      end
      nil
    end

    # Ansible's UnimplementedStrategy fail_json text; the distro is
    # rendered capitalized the way get_distribution presents it.
    private def unimplemented_failure(distro : String?) : PluginResult
      msg_platform = distro ? "Linux (#{distro[0].upcase}#{distro[1..]})" : "Linux"
      PluginResult.new(
        changed: false,
        failed: true,
        msg: "hostname module cannot be used on platform #{msg_platform}",
      )
    end

    # Ansible's FileStrategy (the Debian-family auto-detect target,
    # also SLES with /etc/HOSTNAME): current == permanent == the file's
    # stripped content ("" when missing), set_current_hostname is a no-op,
    # so changed rests entirely on the file and the live kernel hostname
    # is never read or written.
    private def file_strategy(name : String, file : String) : PluginResult
      permanent = File.file?(file) ? File.read(file).strip : ""

      if permanent == name
        return hostname_success(false, name, nil)
      end

      if @check_mode
        return hostname_success(true, name, permanent)
      end

      begin
        File.write(file, name + "\n")
      rescue ex : File::Error
        return PluginResult.new(changed: false, failed: true,
          msg: "failed to update hostname: #{python_os_error_message(ex)}")
      end

      hostname_success(true, name, permanent)
    end

    # SystemdStrategy (use: systemd / use: debian - Ansible's STRATS
    # maps both to Systemd). Reads even happen in check mode; the permanent
    # hostname is set before the transient one (Ansible's own ordering
    # to avoid NetworkManager complaints), each preceded by its >64-char
    # guard so the guard only fires when that half actually needs setting.
    private def systemd_strategy(name : String) : PluginResult
      # Ansible resolves hostnamectl via get_bin_path at strategy
      # construction - an explicitly requested systemd strategy fails
      # outright when the binary is missing (live-verified message),
      # unlike the auto-detect path's fallback.
      probe = remote_exec("command -v hostnamectl >/dev/null 2>&1")
      if probe[:exit_code] != 0
        path_list = remote_exec("printf '%s' \"$PATH\"")[:stdout]
        return PluginResult.new(
          changed: false,
          failed: true,
          msg: "Failed to find required executable \"hostnamectl\" in paths: #{path_list}:/sbin:/usr/sbin:/usr/local/sbin",
        )
      end

      transient = read_hostnamectl("--transient status")
      return transient if transient.is_a?(PluginResult)
      permanent = read_hostnamectl("--static status")
      return permanent if permanent.is_a?(PluginResult)

      transient_name = transient.as(String)
      permanent_name = permanent.as(String)

      changed = transient_name != name || permanent_name != name

      unless changed
        return hostname_success(false, name, nil)
      end

      # Ansible picks the pre-update CURRENT hostname for the diff's
      # before side, and only falls back to the permanent one when the
      # current already matches the requested name (the transient can
      # match while the static does not).
      name_before = transient_name != name ? transient_name : permanent_name

      if @check_mode
        return hostname_success(true, name, name_before)
      end

      set_failure = systemd_set_phase(name, transient_name, permanent_name)
      return set_failure if set_failure

      hostname_success(true, name, name_before)
    end

    # The set-phase half of the systemd strategy: permanent first, then
    # transient, each with its own >64-char guard (only fired when that
    # half actually needs setting). Returns nil on success.
    private def systemd_set_phase(name : String, transient_name : String, permanent_name : String) : PluginResult?
      if permanent_name != name
        return too_long_failure(name) if name.size > 64
        result = remote_exec("hostnamectl --pretty --static set-hostname #{Shell.single_quote(name)}")
        return command_failure(result) if result[:exit_code] != 0
      end

      if transient_name != name
        return too_long_failure(name) if name.size > 64
        result = remote_exec("hostnamectl --transient set-hostname #{Shell.single_quote(name)}")
        return command_failure(result) if result[:exit_code] != 0
      end

      nil
    end

    # RedHatStrategy (use: redhat) - edits ONLY /etc/sysconfig/network's
    # HOSTNAME= line. No transient change, no /etc/hostname, no commands.
    # A file without a HOSTNAME entry (or missing entirely) fails even in
    # check mode and even when the name already matches - Ansible
    # reads the permanent hostname unconditionally first (live-verified).
    private def redhat_strategy(name : String) : PluginResult
      network_file = "/etc/sysconfig/network"
      permanent = ""
      found = false

      if File.exists?(network_file)
        File.each_line(network_file) do |line|
          stripped = line.strip
          next unless stripped.starts_with?("HOSTNAME")
          eq = stripped.index('=')
          permanent = eq ? stripped[(eq + 1)..].strip : ""
          found = true
          break
        end
      end

      unless found
        return PluginResult.new(
          changed: false,
          failed: true,
          msg: "Unable to locate HOSTNAME entry in /etc/sysconfig/network",
        )
      end

      if permanent == name
        return hostname_success(false, name, nil)
      end

      if @check_mode
        return hostname_success(true, name, permanent)
      end

      # Ansible's set_permanent_hostname: rewrite the file line by
      # line, replacing the HOSTNAME= line (appending one if somehow
      # absent - unreachable past the read guard above, kept for shape
      # fidelity), preserving everything else including line endings.
      lines = File.read(network_file).split('\n')
      replaced = false
      lines = lines.map do |line|
        if !replaced && line.strip.starts_with?("HOSTNAME")
          replaced = true
          "HOSTNAME=#{name}"
        else
          line
        end
      end
      unless replaced
        had_trailing_newline = lines.last == ""
        lines.insert(had_trailing_newline ? lines.size - 1 : lines.size, "HOSTNAME=#{name}")
      end
      begin
        File.write(network_file, lines.join('\n'))
      rescue ex : File::Error
        return PluginResult.new(changed: false, failed: true,
          msg: "failed to update hostname: #{python_os_error_message(ex)}")
      end

      hostname_success(true, name, permanent)
    end

    # AlpineStrategy (use: alpine) - runs `hostname -F /etc/hostname` FIRST
    # (with the file's OLD content, live-verified: Ansible's
    # AlpineStrategy extends FileStrategy, so its set_current_hostname
    # no-ops and only the -F call runs), then writes the file.
    # Idempotency comes from the file content alone.
    private def alpine_strategy(name : String) : PluginResult
      hostname_file = "/etc/hostname"

      probe = remote_exec("command -v hostname >/dev/null 2>&1")
      if probe[:exit_code] != 0
        path_list = remote_exec("printf '%s' \"$PATH\"")[:stdout]
        return PluginResult.new(
          changed: false,
          failed: true,
          msg: "Failed to find required executable \"hostname\" in paths: #{path_list}:/sbin:/usr/sbin:/usr/local/sbin",
        )
      end

      permanent = File.exists?(hostname_file) ? File.read(hostname_file).strip : ""

      if permanent == name
        return hostname_success(false, name, nil)
      end

      if @check_mode
        return hostname_success(true, name, permanent)
      end

      result = remote_exec("hostname -F #{Shell.single_quote(hostname_file)}")
      return command_failure(result) if result[:exit_code] != 0

      begin
        File.write(hostname_file, name + "\n")
      rescue ex : File::Error
        return PluginResult.new(changed: false, failed: true,
          msg: "failed to update hostname: #{python_os_error_message(ex)}")
      end

      hostname_success(true, name, permanent)
    end

    # OpenRCStrategy (use: openrc) - edits /etc/conf.d/hostname's
    # hostname="..." line. Ansible's reader slices line[10:] (one
    # character PAST the opening quote, so an unquoted `hostname=x` loses
    # its first character) and returns nil when no hostname= line exists,
    # which crashes Ansible's diff build with a TypeError
    # (live-verified) - replicated as a failure here. A missing file reads
    # as "" and the write path produces a lone "\n" (live-verified); a
    # missing /etc/conf.d directory fails the write with Ansible's
    # "failed to update hostname: [Errno 2] ..." text (live-verified).
    private def openrc_strategy(name : String) : PluginResult
      conf_file = "/etc/conf.d/hostname"
      permanent : String? = nil

      if File.exists?(conf_file)
        File.each_line(conf_file) do |line|
          stripped = line.strip
          if stripped.starts_with?("hostname=")
            permanent = stripped[10..].to_s.strip('"')
            break
          end
        end
      else
        permanent = ""
      end

      if permanent.nil?
        # Ansible builds 'hostname = ' + None in main() and the %s
        # formatting raises TypeError; the crash wrapper renders the
        # bare detail (live-verified: the registered msg is the bare
        # "Task failed: Module failed." brief).
        return PluginResult.module_crash("")
      end

      if permanent == name
        return hostname_success(false, name, nil)
      end

      if @check_mode
        return hostname_success(true, name, permanent)
      end

      lines = File.exists?(conf_file) ? File.read(conf_file).lines.map(&.strip) : [] of String
      replaced = false
      lines = lines.map do |line|
        if !replaced && line.starts_with?("hostname=")
          replaced = true
          "hostname=\"#{name}\""
        else
          line
        end
      end
      begin
        File.write(conf_file, lines.join('\n') + "\n")
      rescue ex : File::Error
        return PluginResult.new(changed: false, failed: true,
          msg: "failed to update hostname: #{python_os_error_message(ex)}")
      end

      hostname_success(true, name, permanent)
    end

    # FreeBSDStrategy (use: freebsd) - current name from the `hostname`
    # command (read before the permanent one, like Ansible's main()),
    # permanent from /etc/rc.conf.d/hostname's hostname= line (the same
    # line[10:].strip('"') reader OpenRC uses, "" for a missing file).
    # Update order is BaseStrategy's: current first (`hostname name`),
    # then the file write - live-verified: a missing rc.conf.d directory
    # fails the write AFTER the current set already ran. A file that
    # exists but has no hostname= line reads back nil in Ansible, so
    # the diff crashes exactly like the OpenRC case.
    private def freebsd_strategy(name : String) : PluginResult # ameba:disable Metrics/CyclomaticComplexity
      cmd = resolve_required_binary("hostname")
      return cmd if cmd.is_a?(PluginResult)

      current = read_hostname_command(cmd.as(String))
      return current if current.is_a?(PluginResult)

      conf_file = "/etc/rc.conf.d/hostname"
      permanent : String? = nil
      if File.exists?(conf_file)
        File.each_line(conf_file) do |line|
          stripped = line.strip
          if stripped.starts_with?("hostname=")
            permanent = stripped[10..].to_s.strip('"')
            break
          end
        end
      else
        permanent = ""
      end

      if permanent.nil?
        return PluginResult.module_crash("unsupported operand type(s) for +: 'str' and 'NoneType'")
      end

      changed = current.as(String) != name || permanent != name
      return hostname_success(false, name, nil) unless changed

      name_before = current.as(String) != name ? current.as(String) : permanent
      return hostname_success(true, name, name_before) if @check_mode

      if current.as(String) != name
        result = remote_exec("#{Shell.single_quote(cmd.as(String))} #{Shell.single_quote(name)}")
        return command_failure(result) if result[:exit_code] != 0
      end

      begin
        lines = File.exists?(conf_file) ? File.read(conf_file).lines.map(&.strip) : [] of String
        replaced = false
        lines = lines.map do |line|
          if !replaced && line.starts_with?("hostname=")
            replaced = true
            "hostname=\"#{name}\""
          else
            line
          end
        end
        lines = ["hostname=\"#{name}\""] if lines.empty?
        File.write(conf_file, lines.join('\n') + "\n")
      rescue ex : File::Error
        return PluginResult.new(changed: false, failed: true,
          msg: "failed to update hostname: #{python_os_error_message(ex)}")
      end

      hostname_success(true, name, name_before)
    end

    # OpenBSDStrategy (use: openbsd) - a FileStrategy over /etc/myname
    # whose current-name half is the `hostname` command: reads are
    # `hostname` then the file, updates run current first (`hostname
    # name`), then the file write. The file read/write failures carry
    # FileStrategy's "failed to read/update hostname: %s" wording
    # (live-verified: a missing /etc/myname in real mode fails with
    # "[Errno 13] Permission denied" here because this host has no
    # writable /etc/myname - the errno is the target's own).
    private def openbsd_strategy(name : String) : PluginResult
      cmd = resolve_required_binary("hostname")
      return cmd if cmd.is_a?(PluginResult)

      current = read_hostname_command(cmd.as(String))
      return current if current.is_a?(PluginResult)

      conf_file = "/etc/myname"
      permanent = File.file?(conf_file) ? File.read(conf_file).strip : ""

      changed = current.as(String) != name || permanent != name
      return hostname_success(false, name, nil) unless changed

      name_before = current.as(String) != name ? current.as(String) : permanent
      return hostname_success(true, name, name_before) if @check_mode

      if current.as(String) != name
        result = remote_exec("#{Shell.single_quote(cmd.as(String))} #{Shell.single_quote(name)}")
        return command_failure(result) if result[:exit_code] != 0
      end

      begin
        File.write(conf_file, name + "\n")
      rescue ex : File::Error
        return PluginResult.new(changed: false, failed: true,
          msg: "failed to update hostname: #{python_os_error_message(ex)}")
      end

      hostname_success(true, name, name_before)
    end

    # SolarisStrategy (use: solaris) - current name from `hostname`,
    # permanent from the svccfg listprop shell command (which Ansible
    # runs through the shell as one string, so a missing svccfg fails
    # with the shell's "not found" rc=127 text, live-verified). Update
    # order is BaseStrategy's: current first (`hostname -t name`), then
    # permanent (`hostname name`).
    private def solaris_strategy(name : String) : PluginResult
      cmd = resolve_required_binary("hostname")
      return cmd if cmd.is_a?(PluginResult)

      current = read_hostname_command(cmd.as(String))
      return current if current.is_a?(PluginResult)

      permanent = remote_exec("/bin/sh -c '/usr/sbin/svccfg -s svc:/system/identity:node listprop -o value config/nodename'")
      return command_failure(permanent) if permanent[:exit_code] != 0
      permanent_name = permanent[:stdout].strip

      changed = current.as(String) != name || permanent_name != name
      return hostname_success(false, name, nil) unless changed

      name_before = current.as(String) != name ? current.as(String) : permanent_name
      return hostname_success(true, name, name_before) if @check_mode

      if current.as(String) != name
        result = remote_exec("#{Shell.single_quote(cmd.as(String))} -t #{Shell.single_quote(name)}")
        return command_failure(result) if result[:exit_code] != 0
      end

      if permanent_name != name
        result = remote_exec("#{Shell.single_quote(cmd.as(String))} #{Shell.single_quote(name)}")
        return command_failure(result) if result[:exit_code] != 0
      end

      hostname_success(true, name, name_before)
    end

    # Ansible's get_bin_path(required=True) for one of the command
    # strategies: the resolved path, or the failure result spelling
    # get_bin_path's message over the directories actually searched
    # (the same text the systemd/alpine probes above hand-roll).
    private def resolve_required_binary(name : String) : String | PluginResult
      found = find_required_binary(name)
      return found if found
      PluginResult.new(
        changed: false,
        failed: true,
        msg: "Failed to find required executable \"#{name}\" in paths: #{@bin_searched_paths}",
      )
    end

    # The `hostname` command read every command strategy shares.
    private def read_hostname_command(cmd : String) : String | PluginResult
      result = remote_exec(Shell.single_quote(cmd))
      return command_failure(result) if result[:exit_code] != 0
      result[:stdout].strip
    end

    # Run one of the strategy's hostnamectl reads; returns the stripped
    # output or a PluginResult failure shaped like Ansible's
    # "Command failed rc=%d, out=%s, err=%s" (live-verified).
    private def read_hostnamectl(args : String) : String | PluginResult
      result = remote_exec("hostnamectl #{args}")
      if result[:exit_code] != 0
        return command_failure(result)
      end
      result[:stdout].strip
    end

    # Format a File::Error the way Python's str(OSError) renders it -
    # Ansible's file-write failure paths fail_json with
    # "failed to update hostname: %s" % to_native(e), where e is the raw
    # OSError, e.g. "[Errno 2] No such file or directory: '/etc/conf.d/hostname'"
    # (live-verified against ansible-core 2.19.4 in a container).
    private def python_os_error_message(ex : File::Error) : String
      os = ex.os_error
      if os.is_a?(Errno)
        "[Errno #{os.value}] #{os.message}: '#{ex.file}'"
      else
        ex.message.to_s
      end
    end

    private def too_long_failure(name : String) : PluginResult
      PluginResult.new(
        changed: false,
        failed: true,
        msg: "name cannot be longer than 64 characters on systemd servers, try a shorter name",
      )
    end

    private def command_failure(result : NamedTuple(exit_code: Int32, stdout: String, stderr: String)) : PluginResult
      PluginResult.new(
        changed: false,
        failed: true,
        msg: "Command failed rc=#{result[:exit_code]}, out=#{result[:stdout]}, err=#{result[:stderr]}",
      )
    end
  end
end

input = STDIN.gets_to_end
config = JSON.parse(input)
plugin = Krikri::HostnamePlugin.new(config)
plugin.run
