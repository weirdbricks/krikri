module Krikri
  module PluginHelpers
    # Ansible's AnsibleModule#get_bin_path:
    #
    #   * opt_dirs (a module's own `path:`-style extra candidates) that
    #     exist on the target, in the order given;
    #   * then EVERY $PATH entry of the module process, verbatim - a
    #     repeated entry really is repeated in the failure message, and so
    #     is an empty one (real appends the split list untouched and only
    #     skips falsy entries while searching);
    #   * then /sbin, /usr/sbin, /usr/local/sbin when the target has them
    #     and they are not already in the list (basic.py appends those
    #     when missing from PATH).
    #
    # The first candidate that is an existing, non-directory, executable
    # file wins, and the probe runs BEFORE any state check, so even a
    # state-only task (`modprobe: name=x state=absent` for an unloaded
    # module) fails on a host that lacks the binary. This engine's plugins
    # used to short-circuit on their own state checks first and report
    # "already in desired state" success where the binary was missing
    # entirely - a false success Ansible never produces. Found via an
    # ad-hoc CLI comparison sweep against ansible, 2026-09-13.
    #
    # The probe goes through the plugin's own remote_exec so it reads the
    # TARGET's PATH (local and SSH alike): the module process's PATH is
    # what get_bin_path sees, so a task's `environment:` PATH replaces it
    # exactly as it does for real ansible (live-verified vs 2.21.6, issue
    # #1992).
    #
    # Every standalone bin-path probe in the engine goes through here:
    # BasePlugin's find_required_binary/missing_executable_message and with
    # them the ~40 plugins that only spell the lookup, plus the modules
    # needing opt_dirs or a whole tool set up front (homebrew/homebrew_cask,
    # osx_defaults, gem, npm, getent, git_config, modprobe, timezone, ufw).
    # Per-module copies of this shell script had each drifted from real
    # ansible's search order and reported list. service/sysvinit are the
    # exception this is not for: their lookups ride inside a larger
    # multi-purpose probe script whose shape is the module's own.
    module GetBinPath
      extend self

      # basic.py's get_bin_path appends these when the target has them,
      # because a non-login shell's PATH routinely lacks them.
      SBIN_DIRS = %w[/sbin /usr/sbin /usr/local/sbin]

      # A shell's `for x in $list` drops the TRAILING empty field, while
      # basic.py's split(':') keeps it - and it lands in the reported list. A
      # sentinel after the PATH keeps that field visible to the loop; a real
      # directory of this name is not a thing.
      PATH_END_MARKER = "__krikri_path_end__"

      # Just the command runner, so a plugin hands in its own remote_exec
      # (same shape as DockerCliProbe::Runner).
      alias Runner = String -> NamedTuple(exit_code: Int32, stdout: String, stderr: String)

      # *searched_paths* is the colon-joined directory list the probe
      # actually searched (see #find).
      def missing_executable_error(name : String, searched_paths : String) : String
        %(Failed to find required executable "#{name}" in paths: #{searched_paths})
      end

      # One binary: the resolved absolute path (nil when nothing
      # executable was found) plus the searched list for the failure
      # message.
      def find(run : Runner, name : String, opt_dirs : Array(String) = [] of String,
               extra_dirs : Array(String) = SBIN_DIRS) : {String?, String}
        found, searched = find_many(run, [name], opt_dirs, extra_dirs)
        # An unresolved name is reported as an empty value by the probe, and
        # an empty Crystal string is truthy - fold it back to nil so a caller
        # cannot mistake "not found" for a resolved path.
        resolved = found[name]?
        {resolved.nil? || resolved.empty? ? nil : resolved, searched}
      end

      # Several binaries in ONE round trip, which is what the modules
      # resolving their whole tool set up front need (timezone, ufw).
      # Returns the resolved path per name - an empty value, not an absent
      # key, when that one is missing, because the callers index the hash
      # (timezone's @bins["cp"].empty?) - plus the shared searched list.
      #
      # *report_extra_dirs* is for the one module (ufw) whose commands
      # probe a wider set of directories than basic.py would report: the
      # search keeps going into those, the message quotes what real
      # ansible would have reported. Omitted means "same list".
      def find_many(run : Runner, names : Array(String), opt_dirs : Array(String) = [] of String,
                    extra_dirs : Array(String) = SBIN_DIRS,
                    report_extra_dirs : Array(String)? = nil) : {Hash(String, String), String}
        output = run.call(probe_script(names, opt_dirs, extra_dirs, report_extra_dirs || extra_dirs))[:stdout].to_s
        found = Hash(String, String).new
        searched = ""
        output.each_line do |line|
          key, _, value = line.strip.partition('=')
          if key.starts_with?("bin:")
            found[key.lchop("bin:")] = value
          elsif key == "searched"
            searched = value
          end
        end
        {found, searched}
      end

      private def probe_script(names : Array(String), opt_dirs : Array(String),
                               extra_dirs : Array(String), report_extra_dirs : Array(String)) : String
        candidate_dirs = opt_dirs.map { |dir| Process.quote(dir) }.join(" ")
        extra = extra_dirs.map { |dir| Process.quote(dir) }.join(" ")
        reported_extra = report_extra_dirs.map { |dir| Process.quote(dir) }.join(" ")
        name_list = names.map { |name| Process.quote(name) }.join(" ")
        <<-SH
          dirs=""
          reported=""
          for d in #{candidate_dirs}; do
            [ -n "$d" ] || continue
            [ -e "$d" ] || continue
            dirs="${dirs:+$dirs:}$d"
            reported="${reported:+$reported:}$d"
          done
          old_ifs=$IFS
          IFS=:
          path_with_end="$PATH:#{PATH_END_MARKER}"
          for d in $path_with_end; do
            [ "$d" = "#{PATH_END_MARKER}" ] && continue
            dirs="${dirs:+$dirs:}$d"
            reported="${reported:+$reported:}$d"
          done
          IFS=$old_ifs
          for d in #{extra}; do
            [ -n "$d" ] || continue
            [ -e "$d" ] || continue
            case ":$dirs:" in *":$d:"*) continue ;; esac
            dirs="${dirs:+$dirs:}$d"
          done
          for d in #{reported_extra}; do
            [ -n "$d" ] || continue
            [ -e "$d" ] || continue
            case ":$reported:" in *":$d:"*) continue ;; esac
            reported="${reported:+$reported:}$d"
          done
          printf 'searched=%s\\n' "$reported"
          for name in #{name_list}; do
            found=""
            old_ifs=$IFS
            IFS=:
            for d in $dirs; do
              [ -n "$d" ] || continue
              [ -d "$d/$name" ] && continue
              [ -f "$d/$name" ] || continue
              [ -x "$d/$name" ] || continue
              found="$d/$name"
              break
            done
            IFS=$old_ifs
            printf 'bin:%s=%s\\n' "$name" "$found"
          done
          SH
      end
    end
  end
end
