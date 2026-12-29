require "json"
require "process"
require "../shell"

module Krikri
  # The rsync-invocation core of ansible.posix.synchronize, shared by both
  # entry points that need it:
  #
  #   - SynchronizeActionPlugin (controller-side action plugin - the normal
  #     task-execution path; see its own file for why synchronize is
  #     controller-side here, same as Ansible)
  #   - plugins/synchronize.cr (the standalone/fat plugin binary, kept for
  #     `--async`/manual invocation on whatever host the "local" rsync end
  #     is - same split as debug/pause)
  #
  # Behavior matched to Ansible.posix's the Ansible module (the
  # module half; the action-plugin half only munges src/dest into remote
  # `user@host:path` form and resolves the private key/port before handing
  # over). Argument order, flag spelling, and the itemize-changes protocol
  # all follow that source verbatim:
  #
  #   - every flag rsync gets is the Ansible module's own (including the
  #     non-obvious ones: --delete-after for delete:, --delay-updates -F
  #     by default, --archive plus explicit --no-X for each toggle that
  #     was EXPLICITLY turned off under a default-on archive:)
  #   - changed detection is rsync's own: the command always runs with
  #     `--out-format=<<CHANGED>>%i %n%L`, so every item rsync actually
  #     created/updated/attribute-changed/deleted gets a `<<CHANGED>>`-
  #     prefixed itemize line and an untouched tree prints nothing at
  #     all - "any marker line => changed" is exactly Ansible's own
  #     `changed = changed_marker in out` test (with the documented
  #     link_dest exception, where a leading `.` itemize char means
  #     "hard-linked, no change")
  module SynchronizeRsync
    CHANGED_MARKER = "<<CHANGED>>"

    struct RsyncResult
      property rc : Int32
      property output : String
      property error : String
      property command : Array(String)

      def initialize(@rc : Int32, @output : String, @error : String, @command : Array(String))
      end
    end

    # Builds the full rsync argv for one synchronize invocation. *src* and
    # *dest* must already be FINAL (the caller munged remote ends into
    # user@host:path form first); everything else is read from *params*
    # with the Ansible module's own defaults. *private_key*/*dest_port* are
    # the caller-resolved connection values (param override, then
    # inventory vars) that feed the `--rsh=` ssh command when either path
    # is remote (contains ':'). *password* (the caller-resolved
    # ansible_password/ansible_ssh_pass - controller-side rsync only) wraps
    # that rsh ssh in `sshpass -e` - but only when *wrap_rsh_sshpass* is
    # also true (the controller-side caller passes
    # SSHManager.sshpass_available?; without sshpass the ssh stays
    # unwrapped and inherits the askpass env overlay from #run's *env*,
    # matching the delivery mechanism every other spawn site picks); the
    # password itself travels in SSHPASS (see #run's *env*), never in
    # the argv or the rsh string.
    def self.build_argv(src : String, dest : String, params : Hash(String, String),
                        private_key : String? = nil, dest_port : Int32? = nil,
                        password : String? = nil, wrap_rsh_sshpass : Bool = true,
                        rsh : String? = nil) : Array(String)
      argv = [rsync_binary(params)]

      # delay_updates defaults true, compress defaults true (Ansible module
      # argument_spec), both explicit-false suppressible.
      argv << "--delay-updates" << "-F" if bool(params["delay_updates"]?, default: true)
      argv << "--compress" if bool(params["compress"]?, default: true)
      argv << "--timeout=#{params["rsync_timeout"]}" if int?(params["rsync_timeout"]?)
      # Ansible module appends --dry-run right here, immediately after the
      # timeout flag and BEFORE the delete/archive flags
      # (synchronize.py:503-504) - not at the tail of the argv.
      argv << "--dry-run" if bool(params["_ansible_check_mode"]?)
      argv << "--delete-after" if bool(params["delete"]?)
      argv << "--existing" if bool(params["existing_only"]?)
      argv << "--checksum" if bool(params["checksum"]?)
      argv << "--copy-links" if bool(params["copy_links"]?)

      archive = bool(params["archive"]?, default: true)
      if archive
        argv << "--archive"
        # Each toggle defaults to archive's value; only an EXPLICIT false
        # cancels its half of --archive (Ansible module: --no-recursive etc.
        # under the archive branch) - absent means "follow archive", so
        # the tri-state bool_opt (nil for absent) is load-bearing here.
        argv << "--no-recursive" if bool_opt(params["recursive"]?) == false
        argv << "--no-links" if bool_opt(params["links"]?) == false
        argv << "--no-perms" if bool_opt(params["perms"]?) == false
        argv << "--no-times" if bool_opt(params["times"]?) == false
        argv << "--no-owner" if bool_opt(params["owner"]?) == false
        argv << "--no-group" if bool_opt(params["group"]?) == false
      else
        argv << "--recursive" if bool_opt(params["recursive"]?) == true
        argv << "--links" if bool_opt(params["links"]?) == true
        argv << "--perms" if bool_opt(params["perms"]?) == true
        argv << "--times" if bool_opt(params["times"]?) == true
        argv << "--owner" if bool_opt(params["owner"]?) == true
        argv << "--group" if bool_opt(params["group"]?) == true
      end
      argv << "--dirs" if bool(params["dirs"]?)

      link_dest = parse_list(params["link_dest"]?)

      if needs_rsh?(src, dest)
        # A caller-supplied rsh (the SSM transport) replaces the ssh command
        # wholesale: there is no ssh to configure, so key/port/verify_host
        # and _ssh_args have nothing to apply to.
        argv << "--rsh=#{rsh}" if rsh
        unless rsh
          has_rsh_opt = rsync_opts(params).any?(&.includes?("--rsh"))
          # Ansible module: `ssh -S none` (no multiplexing by default), the
          # private key, the port, and - unless verify_host: - the same
          # no-host-key-check pair its own non-interactive runs use.
          unless has_rsh_opt
            # The module resolves its ssh with get_bin_path('ssh',
            # required=True), so the reported cmd carries /usr/bin/ssh
            # rather than the bare name. The bare name stays as the
            # fallback for a machine whose PATH search finds nothing (the
            # spawn then fails the way it always did).
            ssh_path = resolve_bin_path("ssh") || "ssh"
            ssh_cmd = (password && wrap_rsh_sshpass) ? "sshpass -e #{ssh_path}" : ssh_path
            # ssh_connection_multiplexing: true keeps ssh's own control
            # socket rather than the module's default `-S none`.
            ssh_cmd += " -S none" unless bool(params["ssh_connection_multiplexing"]?)
            ssh_cmd += " -i #{private_key}" if private_key
            ssh_cmd += " -o Port=#{dest_port}" if dest_port
            unless bool(params["verify_host"]?)
              ssh_cmd += " -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null"
            end
            # ansible.posix's `_ssh_args` - the connection's ssh_args +
            # ssh_common_args + ssh_extra_args, folded into ONE string by
            # the action plugin and ONLY when the task sets
            # use_ssh_args: yes (its own `use_ssh_args and
            # transport == 'ssh'` gate) - rides along verbatim here,
            # exactly like the module's own `ssh_cmd_str += ' %s' %
            # ssh_args`. Absent (the default), the rsh keeps NOT carrying
            # ansible_ssh_common_args, matching real behavior.
            if ssh_args = params["_ssh_args"]?.try { |value| value unless value.empty? }
              ssh_cmd += " #{ssh_args}"
            end
            argv << "--rsh=#{ssh_cmd}"
          end
        end
      end

      argv << "--rsync-path=#{params["rsync_path"]}" if params["rsync_path"]? && !params["rsync_path"].empty?
      argv.concat(rsync_opts(params))
      argv << "--partial" if bool(params["partial"]?)

      unless link_dest.empty?
        argv << "-H"
        argv << "-vv"
        link_dest.each do |entry|
          argv << "--link-dest=#{File.expand_path(entry)}"
        end
      end

      argv << "--out-format=#{CHANGED_MARKER}%i %n%L"
      argv << src
      argv << dest
      argv
    end

    # The command STRING the Ansible module reports as `cmd`: every element
    # space-joined, with shlex.quote applied exactly where the real
    # module applies it - the values of --rsh=, --rsync-path=,
    # --out-format= and --link-dest=, plus the trailing src and dest
    # (cmd.append(shlex_quote(source)) / cmd.append(shlex_quote(dest))).
    # Safe tokens stay bare (Shell.quote_arg mirrors shlex.quote), so
    # plain local paths render unquoted exactly like Ansible's.
    QUOTED_VALUE_PREFIXES = ["--rsh=", "--rsync-path=", "--out-format=", "--link-dest="]

    def self.cmd_string(argv : Array(String)) : String
      parts = argv.map do |arg|
        if prefix = QUOTED_VALUE_PREFIXES.find { |pfx| arg.starts_with?(pfx) }
          prefix + Shell.quote_arg(arg[prefix.size..])
        else
          arg
        end
      end
      if parts.size >= 3
        parts[-2] = Shell.quote_arg(parts[-2])
        parts[-1] = Shell.quote_arg(parts[-1])
      end
      parts.join(" ")
    end

    # The sbin dirs ansible.module_utils.common.process.get_bin_path appends
    # to $PATH when they exist and are not already listed: a non-login
    # shell's PATH routinely lacks them, and modules resolving rsync must
    # still find a binary living there.
    SBIN_FALLBACK_DIRS = ["/sbin", "/usr/sbin", "/usr/local/sbin"]

    # The exact directory list get_bin_path searches, in order - $PATH's
    # entries (empty ones included, like Python's split) followed by the
    # sbin fallbacks. The list is also what the resolve failure quotes, so
    # it has to be built once and shared by the lookup and the message.
    def self.bin_path_search_dirs(path : String? = ENV["PATH"]?) : Array(String)
      dirs = (path || "").split(':')
      SBIN_FALLBACK_DIRS.each do |dir|
        dirs << dir unless dirs.includes?(dir) || !Dir.exists?(dir)
      end
      dirs
    end

    # get_bin_path's ValueError, which the synchronize module turns into its
    # fail_json msg: `rsync = module.get_bin_path(rsync, required=True)` runs
    # before any rsync invocation, so a host without rsync fails the task
    # HERE. An engine that instead spawns the bare name reports its own exec
    # error, a message real never produces (issue #1643).
    def self.missing_executable_error(name : String, search_dirs : Array(String) = bin_path_search_dirs) : String
      %(Failed to find required executable "#{name}" in paths: #{search_dirs.join(':')})
    end

    # Ansible module: `if '/' not in rsync: rsync = get_bin_path(rsync,
    # required=True)` - the reported cmd carries the RESOLVED path
    # (/usr/bin/rsync), not the bare name. nil when the bare name is on no
    # searched directory: real fails the task rather than exec'ing it. Runs
    # wherever the module itself runs: controller-side in the action
    # plugin's local-rsync branches, on the host in the standalone module
    # binary.
    def self.resolve_bin_path(name : String, search_dirs : Array(String) = bin_path_search_dirs) : String?
      return name if name.includes?('/')
      search_dirs.each do |dir|
        next if dir.empty?
        candidate = File.join(dir, name)
        return candidate if File.file?(candidate) && File::Info.executable?(candidate)
      end
      nil
    end

    def self.run(argv : Array(String), env : Hash(String, String)? = nil) : RsyncResult
      # Real hands run_command the JOINED command string, which it
      # shlex-splits before exec - so an empty rsync_opts element shows up
      # in the reported cmd as a doubled space but never reaches rsync.
      exec_argv = argv.reject(&.empty?)
      out_io = IO::Memory.new
      err_io = IO::Memory.new
      process = Process.new(exec_argv[0], exec_argv[1..], env: env, output: out_io, error: err_io)
      status = process.wait
      RsyncResult.new(
        rc: status.exit_code || 1,
        output: out_io.to_s,
        error: err_io.to_s,
        command: argv
      )
    end

    # True when either final path is an rsync remote spec (`host:path`,
    # `user@host:path`, or rsync:// URL) - the Ansible module's
    # is_rsh_needed, which exempts an rsync:// URL on EITHER end (the URL
    # carries its own transport). Two plain local paths (the delegate_to:
    # localhost idiom) need no remote shell.
    def self.needs_rsh?(src : String, dest : String) : Bool
      return false if src.starts_with?("rsync://") || dest.starts_with?("rsync://")
      src.includes?(':') || dest.includes?(':')
    end

    # The module's own rsync:// guard, which runs before is_rsh_needed:
    # rsync has no local end at all when both sides are URLs.
    BOTH_REMOTE_MESSAGE = "either src or dest must be a localhost"

    def self.both_remote?(src : String, dest : String) : Bool
      src.starts_with?("rsync://") && dest.starts_with?("rsync://")
    end

    # The module's link_dest recursion guard, a string-prefix test on the
    # absolute directory that holds dest (synchronize.py compares
    # os.path.abspath(os.path.dirname(dest)) against each absolute
    # link_dest with str.find == 0). nil when the layout is safe.
    def self.link_dest_recursion_error(dest : String, link_dest : Array(String)) : String?
      destination_path = python_abspath(python_dirname(dest))
      link_dest.each do |entry|
        next unless destination_path.starts_with?(python_abspath(entry))
        return "Hardlinking into a subdirectory of the source would cause recursion. #{destination_path} and #{dest}"
      end
      nil
    end

    # os.path.abspath: normpath resolves against the cwd and drops a
    # trailing separator (Crystal's expand_path keeps it).
    private def self.python_abspath(path : String) : String
      expanded = File.expand_path(path)
      expanded.size > 1 ? expanded.rstrip('/') : expanded
    end

    # os.path.dirname: posixpath.split cuts at the LAST slash and then
    # rstrips the head, so a trailing slash makes the path its own dirname
    # ("/a/b/" -> "/a/b", not Crystal File.dirname's "/a").
    private def self.python_dirname(path : String) : String
      index = path.rindex('/')
      return "." unless index
      head = path[0..index]
      head = head.rstrip('/') unless head.each_char.all?('/')
      head.empty? ? "/" : head
    end

    # The Ansible module's changed test: any itemize line at all - except the
    # link_dest case, where rsync prints a leading-`.` itemize char for
    # each file it hard-linked WITHOUT changing, and the Ansible module's own
    # test is literally `(changed_marker + '.') not in out`.
    def self.changed?(output : String, link_dest : Bool = false) : Bool
      if link_dest
        !output.includes?("#{CHANGED_MARKER}.")
      else
        output.includes?(CHANGED_MARKER)
      end
    end

    # Strips the markers back off, keeping one itemize line (marker
    # removed) per real change - the Ansible module's msg/stdout_lines/diff
    # payload. Ansible's msg is `out.replace(changed_marker, '')`: the raw
    # rsync stdout WITH its trailing newline (round 995004
    # synchronize_push: real msg ends 'a\\n', a join("\n") loses that).
    # stdout_lines still drops empty lines, exactly like Ansible's split +
    # remove-'' loop.
    def self.clean_output(output : String) : String
      cleaned = output.lines.reject(&.empty?).map do |line|
        line.starts_with?(CHANGED_MARKER) ? line[CHANGED_MARKER.size..] : line
      end.join("\n")
      cleaned = cleaned + "\n" if output.includes?("\n") && !cleaned.empty?
      cleaned
    end

    # _format_rsync_rsh_target - builds `user@host:path` for the remote
    # end, preserving an already-qualified path (user@host:path as written
    # in the task, or an rsync:// URL) untouched. IPv6 hosts get the
    # [user@addr]:path bracket form rsync's ssh transport requires.
    def self.format_rsh_target(host_addr : String, path : String, user : String?) : String
      return path if path.starts_with?("rsync://")

      user_prefix = user ? "#{user}@" : ""
      if host_addr.includes?(':')
        return "[#{user_prefix}#{host_addr}]:#{path}"
      end

      unless path.includes?(':')
        return "#{user_prefix}#{host_addr}:#{path}"
      end

      return "#{user_prefix}#{path}" unless path.includes?('@')
      path
    end

    # The Ansible module's `_substitute_controller` failure text. The
    # module runs substitute_controller() on BOTH paths before it looks at
    # either one, so the flag alone fails a task whose paths contain no
    # `localhost:` at all (issue #1629).
    CONTROLLER_HOSTNAME_FAILURE = "Could not determine controller hostname for rsync to send to"

    # substitute_controller()'s client_addr: the first whitespace-separated
    # token of SSH_CLIENT, falling back to SSH_CONNECTION. Real unpacks
    # `env.split(None, 1)` into exactly two names, so a variable that is set
    # but carries fewer than two tokens raises ValueError (the same
    # fail_json) and does NOT fall through to the next variable - mirror
    # that ordering instead of retrying a malformed value.
    def self.controller_addr : String?
      {"SSH_CLIENT", "SSH_CONNECTION"}.each do |name|
        raw = ENV[name]? || next
        fields = raw.split(/\s+/).reject(&.empty?)
        return nil if fields.size < 2
        return fields.first
      end
      nil
    end

    # substitute_controller()'s rewrite: only a path that STARTS with
    # `localhost:` is touched (the action plugin's user@host: qualification
    # runs first, so an already-qualified `user@localhost:path` is left
    # alone - live-verified).
    def self.substitute_controller(path : String, client_addr : String) : String
      return path unless path.starts_with?("localhost:")
      "#{client_addr}:#{path["localhost:".size..]}"
    end

    def self.bool(value : String?, default : Bool = false) : Bool
      return default unless value
      normalized = value.strip.downcase
      return true if ["true", "yes", "on", "1", "y", "t"].includes?(normalized)
      return false if ["false", "no", "off", "0", "n", "f"].includes?(normalized)
      default
    end

    # Tri-state form: nil when the param is absent (the caller decides
    # what "absent" follows - for the archive toggles that's archive's
    # own value, per the Ansible module's type: bool-without-default spec).
    def self.bool_opt(value : String?) : Bool?
      return nil unless value
      normalized = value.strip.downcase
      return true if ["true", "yes", "on", "1", "y", "t"].includes?(normalized)
      return false if ["false", "no", "off", "0", "n", "f"].includes?(normalized)
      nil
    end

    private def self.int?(value : String?) : Bool
      return false unless value
      # The module tests truthiness of the converted int: 0 suppresses
      # --timeout, any other value (negative included) emits it.
      value.strip =~ /\A-?[1-9]\d*\z/ ? true : false
    end

    # The module's `rsync = params.get('_local_rsync_path', 'rsync')`:
    # the action plugin always supplies this from the task var
    # ansible_rsync_path, defaulting to the bare name.
    def self.rsync_binary(params : Hash(String, String)) : String
      path = params["_local_rsync_path"]?
      path && !path.empty? ? path : "rsync"
    end

    # rsync_opts is the ONE list the module extends cmd with verbatim,
    # empty strings included (an empty element leaves the double space
    # the reported cmd shows). parse_list's empty-drop would hide both
    # that arg and the module's warning about it.
    def self.rsync_opts(params : Hash(String, String)) : Array(String)
      value = params["rsync_opts"]?
      return [] of String unless value
      trimmed = value.strip
      parsed = begin
        String.from_json(trimmed)
      rescue
        nil
      end
      return rsync_opts({"rsync_opts" => parsed}) if parsed && !parsed.empty?
      if trimmed.starts_with?('[') && trimmed.ends_with?(']')
        listed = begin
          Array(String).from_json(trimmed)
        rescue
          nil
        end
        return listed.map(&.strip) if listed
      end
      trimmed.split(",", remove_empty: false).map(&.strip)
    end

    EMPTY_RSYNC_OPT_WARNING = "The empty string is present in rsync_opts which will cause rsync to " \
                              "transfer the current working directory. If this is intended, use \".\" " \
                              "instead to get rid of this warning. If this is unintended, check for " \
                              "problems in your playbook leading to empty string in rsync_opts."

    # AnsibleModule.warn() for the empty rsync_opts element - the module
    # emits it before running rsync, so the task result carries it in
    # `warnings` however the transfer ends.
    def self.rsync_opts_warning(params : Hash(String, String)) : String?
      rsync_opts(params).includes?("") ? EMPTY_RSYNC_OPT_WARNING : nil
    end

    # List-shaped params arrive as strings (the wire format every plugin
    # gets) - either a JSON array or comma-separated. Same defensive
    # re-parse find.cr/apt.cr document (a YAML one-element list otherwise
    # becomes ONE string containing literal brackets/quotes).
    def self.parse_list(value : String?) : Array(String)
      return [] of String unless value
      trimmed = value.strip
      # Tolerate double-encoded JSON (a JSON string wrapping the JSON array
      # - the wire format's to_json applied twice): unwrap and re-parse.
      parsed = begin
        String.from_json(trimmed)
      rescue
        nil
      end
      return parse_list(parsed) if parsed && !parsed.empty?
      if trimmed.starts_with?('[') && trimmed.ends_with?(']')
        parsed = begin
          Array(String).from_json(trimmed)
        rescue
          nil
        end
        # ONLY valid JSON - never a Python-repr repair pass. A value that
        # merely LOOKS like a container (a literal `"['a']"` string, or a
        # `{% if %}...{% else %}['a']{% endif %}` block's rendered
        # output) is a plain STRING in ansible-core - native typing
        # requires the template's whole AST to be one output node
        # wrapping one expression, so block-tag output is never
        # re-parsed (live-verified vs ansible-playbook 2.19.11, see
        # apt.cr's parse_package_names). A whole-value `{{ list_var }}`
        # container arg arrives as the double-quoted JSON the wire
        # serialized it to (see substitute_task_params's
        # whole-single-span comment), which the plain JSON parse above
        # already handles.
        return parsed.map(&.strip).reject(&.empty?) if parsed
      end
      trimmed.split(",").map(&.strip).reject(&.empty?)
    end
  end
end
