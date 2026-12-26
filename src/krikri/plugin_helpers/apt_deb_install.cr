require "./ansible_splitlines"
require "./fetch_tempfile"
require "./http_download"
require "./multiext_split"

module Krikri
  # The `deb:` install machinery of the `apt` module, shared by the
  # `package` module's apt backend so the two can't drift (package's
  # `deb:` tasks once fell through to a silent no-op; see #3401).
  # Requires the including plugin to provide BasePlugin's
  # remote_exec/params/check_mode surface.
  module AptDebInstall
    private class DebInstallEntry
      getter path : String
      getter fields : Hash(String, String)
      getter pkg_name : String
      getter pkg_version : String?
      property installed_version : String? = nil

      def initialize(@path : String, @fields : Hash(String, String), @pkg_name : String, @pkg_version : String?)
      end
    end

    private class DebBreaksProbeCache
      property? loaded : Bool = false
      property exit_code : Int32 = 0
      property stdout : String = ""
    end

    # Drop every remembered probe answer. Called after each host
    # mutation that can change what dpkg-query / apt-cache policy
    # would answer: an apt-get update (cache lists move), an
    # install/remove/upgrade/autoremove/autoclean run, a dpkg -i,
    # and the python3-apt auto-install's update+install pair.
    # apt-mark manual/auto is deliberately NOT here: it rewrites
    # only dpkg's extended_states flags, which neither probe reads.
    # Lives here (not in plugins/apt.cr) because this module is
    # shared with package.cr, whose deb: path runs the same dpkg -i.
    private def forget_apt_probes : Nil
      @dpkg_status_memo = nil
      @apt_candidate_memo = nil
      @apt_policy_memo = nil
    end

    # dpkg-query's `${db:Status-Abbrev}` is desired action, current STATE,
    # then the error flag (the query splits on whitespace, dropping a blank
    # error flag). ansible apt.py's package_status() asks python-apt's
    # `current_state == CURSTATE_INSTALLED`, which is STATE 'i' alone.
    private def dpkg_state_installed?(abbrev : String) : Bool
      abbrev[1]? == 'i'
    end

    # python-apt's Package.installed / Package.is_installed - what apt.py's
    # deb: path and DebPackage.check ask - is `current_ver is not None`,
    # which dpkg fills for every state except not-installed ('n') and
    # config-files ('c'): half-installed ('H'), unpacked ('U'),
    # half-configured ('F') and the trigger states all have a current
    # version. Reading STATE 'i' only made a warm deb: rerun reinstall a
    # half-configured package Ansible skips.
    private def apt_package_installed?(abbrev : String) : Bool
      state = abbrev[1]?
      !state.nil? && state != 'n' && state != 'c'
    end

    private def apt_package_installed?(status : {Bool, String?, String}?) : Bool
      return false unless status
      apt_package_installed?(status[2])
    end

    # One `dpkg-query` round trip for the WHOLE package list instead of
    # one `dpkg -l <pkg>` per package (N+1 remote commands on every
    # multi-package apt task). Returns installed-ness, the installed
    # version and the raw Status-Abbrev ("ii" installed, "rc" removed
    # with config files still on disk, ...) per requested base name; a
    # name dpkg has never heard of (never installed) simply has no line.
    # Keys are the package's own name AND, for a multi-arch package, dpkg's
    # arch-qualified spelling: a task names either (`sudo`, `libc6:i386`)
    # and callers look up both a requested spec and a bare provider name.
    private def dpkg_installed_status(packages : Array(String)) : Hash(String, {Bool, String?, String})
      statuses = Hash(String, {Bool, String?, String}).new
      return statuses if packages.empty?

      # One run asks for the same names repeatedly (state=latest
      # alone probes them up to three times); answer from the
      # per-run memo (declared in plugins/apt.cr) for every name a
      # previous probe already settled, and only round-trip for the
      # rest. The memo is dropped by AptPlugin#forget_apt_probes
      # after any state-changing command, so a hit is always as
      # fresh as the state the probe last read.
      memo = (@dpkg_status_memo ||= {} of String => {Bool, String?, String})
      # Keyed on the names as asked for, arch spelling included:
      # `libc6` and `libc6:i386` resolve to different dpkg records,
      # so a bare-name hit must never answer an arch-qualified ask.
      asked = packages.map { |pkg| split_name_version(pkg)[0] }.uniq!
      missing = asked.reject { |name| memo.has_key?(name) }
      asked.each do |name|
        statuses[name] = memo[name] if memo.has_key?(name)
      end
      return statuses if missing.empty?

      name_list = missing.map { |pkg| shell_single_quote(pkg) }.join(" ")
      # `${binary:Package}`, not `${Package}`: only the arch-qualified
      # spelling tells `libc6:i386` apart from `libc6:amd64`, and that is
      # the key real apt.py's python-apt lookup resolves a requested
      # name against (#2473).
      result = remote_exec("dpkg-query -W -f='${db:Status-Abbrev} ${Version} ${binary:Package}\n' #{name_list} 2>/dev/null")
      result[:stdout].each_line do |line|
        parts = line.split(/\s+/, 3)
        next unless parts.size == 3
        name = parts[2].strip
        bare = name.split(":").first
        # The STATE letter, not the whole pair and not the desired action:
        # a hold-pinned "hi" package is as installed as "ii" for apt.py's
        # package_status() (issue #413). The version stays attached even
        # when this state-i bit is false, because the deb: path's
        # python-apt current_ver rule (#apt_package_installed?) also needs
        # it for half-configured/unpacked states.
        installed = dpkg_state_installed?(parts[0])
        status = {installed, parts[1], parts[0]}
        # A plain name (sudo) prints as itself; a co-installable multi-arch
        # one as `<name>:<arch>`, whose bare form the virtual/provider
        # lookups still ask for. First line wins for a bare duplicate.
        statuses[name] = status unless statuses.has_key?(name)
        statuses[bare] = status unless statuses.has_key?(bare)
      end
      # Remember every asked name this probe settled - including
      # the ones dpkg has no line for (a recorded miss is what keeps
      # state=latest's repeat asks off the target). Keyed exactly as
      # asked: a bare ask also settles the bare key dpkg answered
      # under, an arch-qualified ask only its own spelling.
      asked.each do |name|
        if found = statuses[name]?
          memo[name] = found
        else
          memo[name] = {false, nil, ""}
        end
      end
      statuses
    end

    # Handle `deb:` - install a local .deb file or a URL (downloaded to a
    # temp path first). Idempotency mirrors Ansible's own apt module:
    # read the package's own name+version out of the .deb's control
    # metadata via `dpkg-deb -f`, and skip the install if that exact
    # name/version is already installed.
    private def handle_deb(deb_source : String, lock_timeout : Int32) : PluginResult
      path = deb_source
      downloaded_tmp : String? = nil

      if deb_source.starts_with?("http://") || deb_source.starts_with?("https://") || deb_source.starts_with?("file://")
        path = staged_download_path(deb_source)
        downloaded_tmp = path
        begin
          PluginHelpers::HTTPDownload.download(deb_source, path, download_options)
        rescue ex
          File.delete(path) rescue nil
          PluginHelpers::FetchTempfile.cleanup_module_tmpdir(File.dirname(path))
          return PluginResult.new(
            changed: false,
            failed: true,
            msg: "Failure downloading #{deb_source}, #{download_failure_detail(ex)}"
          )
        end
      end

      @omit_cache_updated = true
      begin
        install_deb_files(path, lock_timeout)
      ensure
        if downloaded_tmp
          File.delete(downloaded_tmp) rescue nil
          PluginHelpers::FetchTempfile.cleanup_module_tmpdir(File.dirname(downloaded_tmp))
        end
      end
    end

    # fetch_file stages downloads in the module tmpdir
    # (`~/.ansible/tmp/ansible-tmp-<time>-<pid>-<rand48>`, created
    # 0700), NEVER in Dir.tempdir: the staged path is quoted verbatim
    # in install_deb's `dpkg ... -i <path> failed` message, and the
    # /tmp shape leaked through krikri-role-tester's masks as a
    # permanent divergence (issue #3557, kurron.plex). The shared
    # FetchTempfile/MultiextSplit helpers own the name shape (see
    # unarchive's staging).
    private def staged_download_path(source : String) : String
      uri_path = source
      begin
        uri_path = URI.parse(source).path || source
      rescue URI::Error
      end
      stem, ext = PluginHelpers::MultiextSplit.split(File.basename(uri_path))
      PluginHelpers::FetchTempfile.create(stem, ext, PluginHelpers::FetchTempfile.module_tmpdir)
    end

    # The same fetch_file-shaped download unarchive uses: ansible's own
    # fetch_url defaults (15s connect / 30s read, 5 redirects, the
    # ansible-httpget User-Agent), so a deb: URL behaves like every other
    # fetch_url download instead of growing its own curl quirks. apt.py's
    # argument_spec has no validate_certs option, so fetch_url's
    # module.params.get('validate_certs', True) always yields True here:
    # deb: URL downloads always verify TLS (unlike unarchive's twin).
    private def download_options : PluginHelpers::HTTPDownload::Options
      PluginHelpers::HTTPDownload::Options.new(
        connect_timeout: 15.seconds,
        read_timeout: 30.seconds,
        max_redirects: 5,
        headers: HTTP::Headers{"User-Agent" => "ansible-httpget"},
        follows_308_redirect: PluginHelpers::UrllibRedirect.follows_308_for(@vars),
      )
    end

    # fetch_file (apt.py's path) interpolates fetch_url's info['msg']
    # verbatim into "Failure downloading <url>, <msg>" - a UrlError,
    # ConnectionFailure or HttpError carries exactly that text. A
    # ContentCopy failure happens after fetch_url already returned (no
    # info['msg']), so the exception's own reason is the closest honest
    # detail available.
    private def download_failure_detail(ex : Exception) : String
      if ex.is_a?(PluginHelpers::HTTPDownload::FetchError)
        case ex.kind
        when .url_error?, .connection_failure?, .http_error?
          return ex.info_msg
        when .content_copy?
          return ex.reason unless ex.reason.empty?
        end
      end
      ex.message || ex.class.name
    end

    # install_deb()'s per-deb loop: every deb in the comma-separated
    # list is validated/checked first, all missing deps and recommends
    # are collected into one apt install() call, and then one dpkg -i
    # runs over the remaining debs.
    private def install_deb_files(debs : String, lock_timeout : Int32) : PluginResult # ameba:disable Metrics/CyclomaticComplexity
      changed = false
      deps_to_install = [] of String
      pkgs_to_install = [] of String

      entries = [] of DebInstallEntry
      metadata_failure : PluginResult? = nil
      debs.split(',').each do |deb_file|
        metadata = read_deb_metadata(deb_file)
        if metadata.is_a?(PluginResult)
          metadata_failure = metadata
          break
        end
        fields = metadata
        pkg_name = fields["Package"]?
        unless pkg_name
          metadata_failure = unable_to_install("'Package'")
          break
        end
        entries << DebInstallEntry.new(deb_file, fields, pkg_name, fields["Version"]?)
      end
      if (failure = metadata_failure) && entries.empty?
        return failure
      end

      install_recommends = true?(@params["install_recommends"]?)
      bare_status_names = [] of String
      candidate_names = Set(String).new
      entries.each do |entry|
        bare_status_names << entry.pkg_name
        deb_dependency_groups(entry.fields).each do |alternatives|
          alternatives.each do |alt|
            bare_status_names << alt.name.split(':').first
            candidate_names << alt.name
          end
        end
        if install_recommends
          parse_dep_string(entry.fields["Recommends"]?).each do |alternatives|
            alternatives.each do |alt|
              bare_status_names << alt.name.split(':').first
              candidate_names << alt.name
            end
          end
        end
      end
      bare_status_names.uniq!
      statuses_by_name = dpkg_installed_status(bare_status_names)
      entries.each do |entry|
        status = statuses_by_name[entry.pkg_name]?
        entry.installed_version = (status && apt_package_installed?(status)) ? status[1] : nil
      end

      conflict_names = Set(String).new
      entries.each do |entry|
        parse_dep_string(entry.fields["Conflicts"]?).each do |alternatives|
          alternatives.each { |alt| conflict_names << alt.name }
        end
      end
      conflict_statuses = conflict_names.empty? ? Hash(String, {Bool, String?, String}).new : dpkg_installed_status(conflict_names.to_a)
      candidates_by_name = candidate_names.empty? ? Hash(String, {Bool, String?}).new : apt_candidates_batch(candidate_names.to_a)

      compare_pairs = [] of {String, String, String}
      entries.each do |entry|
        if (pkg_version = entry.pkg_version) && (installed_ver = entry.installed_version)
          compare_pairs << {pkg_version, "=", installed_ver}
          compare_pairs << {installed_ver, ">", pkg_version} if installed_ver != pkg_version
        end
        unless conflict_statuses.empty?
          compare_pairs.concat(conflict_version_pairs(entry.fields, conflict_statuses))
        end
        if install_recommends
          compare_pairs.concat(recommended_version_pairs(entry.fields, statuses_by_name, candidates_by_name))
        end
      end
      compare = dpkg_version_compares_map(compare_pairs)

      archs : {String, Array(String)}? = nil
      breaks_probe_cache = DebBreaksProbeCache.new
      entries.each do |entry|
        fields = entry.fields
        pkg_name = entry.pkg_name
        pkg_version = entry.pkg_version
        installed_deb_ver = entry.installed_version

        if pkg_version && (installed_ver = installed_deb_ver) &&
           (compare[{pkg_version, "=", installed_ver}]? || false)
          next
        end

        arch = fields["Architecture"]?
        unless arch
          return PluginResult.new(changed: false, failed: true,
            msg: "No Architecture field in the package")
        end
        native_arch, foreign_archs = archs ||= deb_architectures
        if arch != "all" && arch != native_arch && !foreign_archs.includes?(arch)
          return PluginResult.new(changed: false, failed: true,
            msg: "Wrong architecture '#{arch}' -- Run dpkg --add-architecture to add it and update afterwards")
        end

        skip_checks = false
        if (installed_ver = installed_deb_ver) && (deb_ver = pkg_version) &&
           installed_ver != deb_ver &&
           (compare[{installed_ver, ">", deb_ver}]? || false)
          if true?(@params["force"]?) || true?(@params["allow_downgrade"]?)
            skip_checks = true
          else
            return PluginResult.new(changed: false, failed: true,
              msg: "A later version is already installed")
          end
        end

        unless skip_checks
          # DebPackage.check() stops at its first failing stage - the
          # deb's own Conflicts, then the existing-package breaks guard,
          # then dependency resolution - and install_deb()'s force: pass
          # over a failed check leaves missing_deps empty: the deb goes
          # straight to dpkg -i with no apt dependency pre-install.
          check_failure = deb_conflicts_failure(fields, conflict_statuses, compare)
          check_failure ||= deb_breaks_failure(fields, pkg_name, pkg_version, arch, native_arch, foreign_archs, entry.path, breaks_probe_cache)
          picks = [] of String
          if check_failure.nil?
            resolved_picks, dep_failure = resolve_deb_dependencies(fields)
            if dep_failure
              check_failure = dep_failure
            else
              picks = resolved_picks
            end
          end
          if check_failure
            unless true?(@params["force"]?)
              return PluginResult.new(changed: false, failed: true, msg: check_failure)
            end
          else
            deps_to_install.concat(picks)
          end
        end

        if install_recommends && (recommends = fields["Recommends"]?)
          deps_to_install.concat(install_recommended_packages(recommends, statuses_by_name, candidates_by_name, compare))
        end

        pkgs_to_install << entry.path
      end

      if failure = metadata_failure
        return failure
      end

      deps_stdout = ""
      deps_stderr = ""
      deps_diff_prepared : String? = nil
      deps_had_retvals = false
      deps_diff_value : JSON::Any? = nil
      unless deps_to_install.empty?
        deps_result = handle_install(deps_to_install, changed, lock_timeout, deb_deps: true)
        if deps_result.failed?
          return deb_deps_failure(deps_result)
        end
        changed = deps_result.changed?
        if deps_result.extra.has_key?("stdout")
          deps_stdout = deps_result.extra["stdout"].as_s
          deps_stderr = deps_result.extra["stderr"].as_s
          deps_had_retvals = true
          deps_diff_value = deps_result.diff
          deps_diff_prepared = deps_result.diff.try(&.as_h?).try(&.["prepared"]?).try(&.as_s)
        end
        if mark_failure = apt_mark_packages_failure(deps_to_install, manual: false, skip_check_mode: false)
          return mark_failure
        end
      end

      if pkgs_to_install.empty?
        unless deps_had_retvals
          return PluginResult.new(changed: changed, failed: false,
            stdout: "", stderr: "", diff: JSON::Any.new(""),
            key_order: ["changed", "stdout", "stderr", "diff", "stdout_lines", "stderr_lines"])
        end
        return PluginResult.new(changed: changed, failed: false,
          stdout: deps_stdout,
          stderr: deps_stderr,
          diff: deps_diff_value || JSON.parse("{}"),
          key_order: ["changed", "stdout", "stderr", "diff", "stdout_lines", "stderr_lines"])
      end

      dpkg_options_raw = @params["dpkg_options"]? || "force-confdef,force-confold"
      dpkg_flags = dpkg_options_raw.split(',').map { |opt| "--#{opt}" }.join(" ")
      dpkg_flags += " --simulate" if @check_mode
      dpkg_flags += " --force-all" if true?(@params["force"]?)
      # The plain spelling is what the failure message below prints;
      # exec_cmd (env-prefixed, shell-quoted) is what actually runs.
      plain_dpkg_cmd = "dpkg #{dpkg_flags} -i #{pkgs_to_install.join(" ")}"

      exec_cmd = "#{apt_environment_prefix} dpkg #{dpkg_flags} -i #{pkgs_to_install.map { |pkg| shell_single_quote(pkg) }.join(" ")}"
      deb_result = with_policy_rc_d { remote_exec(exec_cmd) }
      forget_apt_probes
      if deb_result[:exit_code] == 0
        if deps_had_retvals
          merged_diff = if prepared = deps_diff_prepared
                          JSON.parse({"prepared" => "#{prepared}\n\n#{deb_result[:stdout]}"}.to_json)
                        else
                          JSON.parse("{}")
                        end
          return PluginResult.new(changed: true, failed: false,
            stdout: deps_stdout + deb_result[:stdout],
            stderr: deps_stderr + deb_result[:stderr],
            diff: merged_diff,
            key_order: ["changed", "stdout", "stderr", "diff", "stdout_lines", "stderr_lines"])
        end
        return PluginResult.new(changed: true, failed: false,
          stdout: deb_result[:stdout],
          stderr: deb_result[:stderr],
          diff: apt_install_diff(deb_result[:stdout]),
          key_order: ["changed", "stdout", "stderr", "diff", "stdout_lines", "stderr_lines"])
      end

      PluginResult.new(
        changed: false,
        failed: true,
        msg: "#{plain_dpkg_cmd} failed",
        stdout: deps_stdout + deb_result[:stdout],
        stderr: deps_stderr + deb_result[:stderr],
        stdout_lines: PluginHelpers::AnsibleSplitlines.split(deps_stdout + deb_result[:stdout]),
        stderr_lines: PluginHelpers::AnsibleSplitlines.split(deps_stderr + deb_result[:stderr]),
        key_order: ["stdout", "stderr", "failed", "msg", "stdout_lines", "stderr_lines"]
      )
    end

    # python-apt's DebPackage(deb_file) construction: apt_inst.DebFile
    # opens the ar archive and extracts control.tar; its SystemError text is
    # wrapped by install_deb as "Unable to install package: <text>". Then
    # the control fields install_deb reads.
    private def read_deb_metadata(path : String) : Hash(String, String) | PluginResult
      unless File.exists?(path)
        return unable_to_install("E:Could not open file #{path} - open (2: No such file or directory)")
      end
      if File.directory?(path)
        return unable_to_install("E:Read error - read (21: Is a directory)")
      end
      if archive_error = deb_archive_error(path)
        return unable_to_install(archive_error)
      end

      info_result = remote_exec("dpkg-deb -f #{shell_single_quote(path)} Package Version Pre-Depends Depends Recommends Architecture Conflicts Replaces Provides")
      if info_result[:exit_code] != 0
        return unable_to_install(info_result[:stderr].strip)
      end
      parse_deb_control_fields(info_result[:stdout])
    end

    # ar archive layout (a .deb is an ar archive): an 8-byte global
    # header, then members with 60-byte headers - 16-byte name, size
    # in a 10-byte field at offset 48, "`\n" trailer - followed by
    # their data, padded to an even byte boundary.
    AR_GLOBAL_HEADER_SIZE =  8
    AR_MEMBER_HEADER_SIZE = 60
    AR_MEMBER_NAME_SIZE   = 16
    AR_MEMBER_SIZE_OFFSET = 48
    AR_MEMBER_SIZE_FIELD  = 10

    private def deb_archive_error(path : String) : String?
      size = File.size(path)
      if size < AR_GLOBAL_HEADER_SIZE
        return "E:read, still have #{AR_GLOBAL_HEADER_SIZE - size} to read but none left"
      end
      magic = Bytes.new(AR_GLOBAL_HEADER_SIZE)
      File.open(path, "r") do |io|
        io.read_fully(magic)
        return "E:Invalid archive signature" unless magic == "!<arch>\n".to_slice

        offset = AR_GLOBAL_HEADER_SIZE.to_i64
        control_found = false
        while offset < size
          if size - offset < AR_MEMBER_HEADER_SIZE
            return "E:read, still have #{AR_MEMBER_HEADER_SIZE - (size - offset)} to read but none left, E:Error reading archive member header"
          end
          header = Bytes.new(AR_MEMBER_HEADER_SIZE)
          io.seek(offset)
          io.read_fully(header)
          unless header[AR_MEMBER_HEADER_SIZE - 2] == '`'.ord && header[AR_MEMBER_HEADER_SIZE - 1] == '\n'.ord
            return "E:Invalid archive member header"
          end
          member_size = String.new(header[AR_MEMBER_SIZE_OFFSET, AR_MEMBER_SIZE_FIELD]).strip.to_i64?
          return "E:Invalid archive member header" unless member_size && member_size >= 0
          member_name = String.new(header[0, AR_MEMBER_NAME_SIZE]).strip.chomp('/')
          control_found = true if member_name.starts_with?("control.tar")
          member_end = offset + AR_MEMBER_HEADER_SIZE + member_size
          if member_end > size
            return "E:Invalid archive member header"
          end
          # ar pads each member's data to an even byte boundary with a newline
          # byte, and apt's archive reader skips it; without the skip an odd-sized
          # member (compressed control/data tarballs usually are) desyncs the
          # next 60-byte header read, turning a valid deb into "Invalid archive
          # member header".
          offset = member_end + ar_padding(member_size)
        end
        return "E:Internal error, could not locate member control.tar.{zstlz4gzxzbz2lzma}" unless control_found
      end
      nil
    end

    private def ar_padding(member_size : Int64) : Int64
      member_size.odd? ? 1_i64 : 0_i64
    end

    private def deb_architectures : {String, Array(String)}
      marker = "==KRIKRI-FOREIGN-ARCHS=="
      result = remote_exec("dpkg --print-architecture; echo '#{marker}'; dpkg --print-foreign-architectures")
      out = result[:stdout]
      if idx = out.index(marker)
        native = out[0...idx].strip
        rest = out[(idx + marker.size)..]? || ""
        foreign = rest.lines.map(&.strip).reject(&.empty?)
      else
        lines = out.lines
        native = (lines.first? || "").strip
        foreign = lines.skip(1).map(&.strip).reject(&.empty?)
      end
      {native, foreign}
    end

    private def deb_conflicts_failure(fields : Hash(String, String), statuses : Hash(String, {Bool, String?, String}), compare : Hash({String, String, String}, Bool)) : String? # ameba:disable Metrics/CyclomaticComplexity
      conflicts = fields["Conflicts"]?
      return nil unless conflicts && !conflicts.empty?
      groups = parse_dep_string(conflicts)
      return nil if groups.empty?
      replaces = parse_dep_string(fields["Replaces"]?)
      failure = String.build do |io|
        groups.each do |alternatives|
          alternatives.each do |alt|
            base_name = alt.name.split(':').first
            status = statuses[alt.name]? || statuses[base_name]?
            next unless status && apt_package_installed?(status) && (installed_ver = status[1])
            matches = if (oper = alt.oper) && (version = alt.version)
                        compare[{installed_ver, oper, version}]? || false
                      else
                        true
                      end
            next unless matches
            next if deb_replaces_package?(replaces, alt.name, installed_ver, compare)
            io << "Conflicts with the installed package '#{base_name}'"
          end
        end
      end
      failure.empty? ? nil : failure
    end

    private def conflict_version_pairs(fields : Hash(String, String), statuses : Hash(String, {Bool, String?, String})) : Array({String, String, String})
      pairs = [] of {String, String, String}
      groups = parse_dep_string(fields["Conflicts"]?)
      return pairs if groups.empty?
      replaces = parse_dep_string(fields["Replaces"]?)
      groups.each do |alternatives|
        alternatives.each do |alt|
          base_name = alt.name.split(':').first
          status = statuses[alt.name]? || statuses[base_name]?
          next unless status && apt_package_installed?(status) && (installed_ver = status[1])
          if (oper = alt.oper) && (version = alt.version)
            pairs << {installed_ver, oper, version}
          end
          replaces.each do |r_alts|
            r_alts.each do |r_alt|
              next unless r_alt.name == alt.name
              if (oper = r_alt.oper) && (target = r_alt.version)
                pairs << {installed_ver, oper, target}
              end
            end
          end
        end
      end
      pairs
    end

    # DebPackage.check_breaks_existing_packages(): after the deb's own
    # Conflicts check and before dependency resolution, fail if the deb
    # leaves an installed package's versioned Depends on the deb's own
    # name unsatisfied, if an installed package's Conflicts targets the
    # deb, or if an installed package's Conflicts names a virtual the
    # deb Provides:. Relations print apt's normalized single-character
    # spellings (a status file's "<<" becomes "<"), and the deb's own
    # Breaks: field is not consulted here (dpkg enforces it at -i time,
    # surfacing as the "dpkg ... failed" shape instead).
    #
    # One dpkg-query round trip over the whole status database mirrors
    # python-apt's whole-cache walk: dpkg-query sorts by name, matching
    # the cache's alphabetical iteration; the first installed package
    # that trips any of the three checks decides, each package checked
    # depends-first (Pre-Depends before Depends), then its Conflicts
    # against the deb's name, then against the deb's Provides names.
    # The Conflicts-against-the-deb direction additionally requires a
    # native-arch deb and a plain (unqualified) conflict target.
    #
    # check()'s multiarch rewrite is mirrored: python-apt qualifies
    # pkgname with a registered foreign-arch deb's arch ("name:i386"),
    # and the dependency direction compares against that spelling.
    private def deb_breaks_failure(fields : Hash(String, String), pkg_name : String, deb_version : String?, deb_arch : String, native_arch : String, foreign_archs : Array(String), deb_path : String, probe_cache : DebBreaksProbeCache) : String? # ameba:disable Metrics/CyclomaticComplexity
      return nil if deb_version.nil?
      match_name = pkg_name
      if deb_arch != "all" && deb_arch != native_arch && foreign_archs.includes?(deb_arch)
        match_name = "#{pkg_name}:#{deb_arch}"
      end
      provides = parse_dep_string(fields["Provides"]?).flat_map(&.map(&.name)).uniq!
      unless probe_cache.loaded?
        probe = remote_exec("dpkg-query -W -f='${db:Status-Abbrev}\t${binary:Package}\t${Pre-Depends}\t${Depends}\t${Conflicts}\n' 2>/dev/null")
        probe_cache.loaded = true
        probe_cache.exit_code = probe[:exit_code]
        probe_cache.stdout = probe[:stdout]
      end
      return nil unless probe_cache.exit_code == 0
      lines = [] of {String, String, String, String}
      probe_cache.stdout.each_line do |line|
        parts = line.split('\t')
        next unless parts.size == 5
        abbrev = parts[0].rstrip
        next unless apt_package_installed?(abbrev)
        name = parts[1].strip
        next if name.empty?
        lines << {name, parts[2], parts[3], parts[4]}
      end
      compare_pairs = [] of {String, String, String}
      lines.each do |_name, pre_depends, depends, conflicts|
        {pre_depends, depends}.each do |dep_field|
          parse_dep_string(dep_field).each do |alternatives|
            alternatives.each do |alt|
              next unless alt.name == match_name
              oper = alt.oper
              version = alt.version
              next if oper.nil? || version.nil?
              compare_pairs << {deb_version, oper, version}
            end
          end
        end
        parse_dep_string(conflicts).each do |alternatives|
          alternatives.each do |alt|
            oper = alt.oper
            version = alt.version
            if alt.name == match_name && !alt.name.includes?(':') && deb_arch == native_arch && oper && version
              compare_pairs << {deb_version, oper, version}
            end
          end
        end
      end
      compares = dpkg_version_compares_map(compare_pairs)
      lines.each do |name, pre_depends, depends, conflicts|
        {pre_depends, depends}.each do |dep_field|
          parse_dep_string(dep_field).each do |alternatives|
            alternatives.each do |alt|
              next unless alt.name == match_name
              oper = alt.oper
              version = alt.version
              next if oper.nil? || version.nil?
              unless compares[{deb_version, oper, version}]? || false
                return "Breaks existing package '#{name}' dependency #{alt.name} (#{breaks_relation(oper)} #{version})"
              end
            end
          end
        end
        parse_dep_string(conflicts).each do |alternatives|
          alternatives.each do |alt|
            oper = alt.oper
            version = alt.version
            if alt.name == match_name && !alt.name.includes?(':') && deb_arch == native_arch
              satisfied = if oper && version
                            compares[{deb_version, oper, version}]? || false
                          else
                            true
                          end
              if satisfied
                comptype = oper ? breaks_relation(oper) : ""
                targetver = version || ""
                return "Breaks existing package '#{name}' conflict: #{alt.name} (#{comptype} #{targetver})"
              end
            end
            if provides.includes?(alt.name) && name != match_name
              return "Breaks existing package '#{name}' that conflict: '#{alt.name}'. But the '#{deb_path}' provides it via: '#{provides.join(",")}'"
            end
          end
        end
      end
      nil
    end

    # apt's internal relation spellings, which the Breaks messages print:
    # a status file's "<<" / ">>" normalize to "<" / ">".
    private def breaks_relation(oper : String) : String
      case oper
      when "<<" then "<"
      when ">>" then ">"
      else           oper
      end
    end

    private def deb_replaces_package?(replaces : Array(Array(DebDepAlternative)), name : String, version : String, compare : Hash({String, String, String}, Bool)) : Bool
      replaces.any? do |alternatives|
        alternatives.any? do |alt|
          next false unless alt.name == name
          if (oper = alt.oper) && (target = alt.version)
            compare[{version, oper, target}]? || false
          else
            true
          end
        end
      end
    end

    private def deb_dependency_groups(fields : Hash(String, String)) : Array(Array(DebDepAlternative))
      parse_dep_string(fields["Depends"]?) + parse_dep_string(fields["Pre-Depends"]?)
    end

    # DebPackage.check()'s dependency half as a helper returning the deps
    # to install or the "Dependency is not satisfiable" failure text.
    private def resolve_deb_dependencies(fields : Hash(String, String)) : {Array(String), String?} # ameba:disable Metrics/CyclomaticComplexity
      deps = [] of String
      dep_groups = deb_dependency_groups(fields)
      return {deps, nil} if dep_groups.empty?

      dep_alt_names = Set(String).new
      dep_groups.each do |alternatives|
        alternatives.each { |alternative| dep_alt_names << alternative.name }
      end
      statuses = dpkg_installed_status(dep_alt_names.to_a.map(&.split(":").first))
      compare_pairs = [] of {String, String, String}
      sat_pair_group = [] of Int32
      dep_groups.each_with_index do |alternatives, group_idx|
        alternatives.each do |alternative|
          next unless (alt_oper = alternative.oper) && (alt_version = alternative.version)
          st = statuses[alternative.name.split(":").first]?
          next unless st && apt_package_installed?(st) && (st_version = st[1])
          compare_pairs << {st_version, alt_oper, alt_version}
          sat_pair_group << group_idx
        end
      end
      sat_answers = dpkg_version_compares(compare_pairs)
      group_satisfied = Array(Bool).new(dep_groups.size, false)
      sat_answers.each_with_index do |satisfied, i|
        group_satisfied[sat_pair_group[i]] = true if satisfied
      end
      unsatisfied = [] of Array(DebDepAlternative)
      dep_groups.each_with_index do |alternatives, group_idx|
        next if group_satisfied[group_idx]
        group_satisfied[group_idx] = alternatives.any? do |alternative|
          next false if alternative.oper || alternative.version
          st = statuses[alternative.name.split(":").first]?
          apt_package_installed?(st)
        end
        unsatisfied << alternatives unless group_satisfied[group_idx]
      end

      unless unsatisfied.empty?
        unsatisfied_alt_names = Set(String).new
        unsatisfied.each do |alternatives|
          alternatives.each { |alternative| unsatisfied_alt_names << alternative.name }
        end
        candidates = apt_candidates_batch(unsatisfied_alt_names.to_a)

        provider_probe_names = Set(String).new
        unsatisfied.each do |alternatives|
          alternatives.each do |alternative|
            res = candidates[alternative.name]?
            next unless res && res[0]
            provider_probe_names << alternative.name if res[1].nil? || !alternative.oper
          end
        end
        providers_map = apt_reverse_provides_batch(provider_probe_names.to_a)
        provider_names = Set(String).new
        providers_map.each_value do |providers|
          providers.each { |provider| provider_names << provider.split(":").first }
        end
        provider_statuses = provider_names.empty? ? Hash(String, {Bool, String?, String}).new : dpkg_installed_status(provider_names.to_a)
        provider_candidates = provider_names.empty? ? Hash(String, {Bool, String?}).new : apt_candidates_batch(provider_names.to_a)

        res_pairs = [] of {String, String, String}
        res_pair_slot = Hash({Int32, Int32}, Int32).new
        prov_pair_slot = Hash({Int32, Int32}, Int32).new
        unsatisfied.each_with_index do |alternatives, group_idx|
          alternatives.each_with_index do |alternative, alt_idx|
            res = candidates[alternative.name]?
            next unless res && res[0] && (res_version = res[1])
            next unless (alt_oper = alternative.oper) && (alt_version = alternative.version)
            res_pair_slot[{group_idx, alt_idx}] = res_pairs.size
            res_pairs << {res_version, alt_oper, alt_version}
          end
        end
        unsatisfied.each_with_index do |alternatives, group_idx|
          alternatives.each_with_index do |alternative, alt_idx|
            res = candidates[alternative.name]?
            next unless res && res[0] && res[1].nil?
            next unless (alt_oper = alternative.oper) && (alt_version = alternative.version)
            providers = providers_map[alternative.name]?
            next unless providers && providers.size == 1
            provider = providers[0].split(":").first
            next if apt_package_installed?(provider_statuses[provider]?)
            pres = provider_candidates[provider]?
            next unless pres && pres[0] && (pres_version = pres[1])
            prov_pair_slot[{group_idx, alt_idx}] = res_pairs.size
            res_pairs << {pres_version, alt_oper, alt_version}
          end
        end
        res_answers = dpkg_version_compares(res_pairs)

        unsatisfied.each_with_index do |alternatives, group_idx|
          provider_satisfied = alternatives.any? do |alternative|
            res = candidates[alternative.name]?
            next false unless res && res[0]
            next false unless res[1].nil? || !alternative.oper
            providers = providers_map[alternative.name]?
            providers && providers.any? { |provider| apt_package_installed?(provider_statuses[provider.split(":").first]?) }
          end
          next if provider_satisfied
          pick : String? = nil
          alternatives.each_with_index do |alternative, alt_idx|
            res = candidates[alternative.name]?
            next unless res && res[0]
            if res[1]
              if alternative.oper && alternative.version
                if pi = res_pair_slot[{group_idx, alt_idx}]?
                  pick = alternative.name if res_answers[pi]
                end
              else
                pick = alternative.name
              end
            else
              providers = providers_map[alternative.name]?
              next unless providers && providers.size == 1
              provider = providers[0].split(":").first
              pres = provider_candidates[provider]?
              next unless pres && pres[0] && pres[1]
              if alternative.oper && alternative.version
                if pi = prov_pair_slot[{group_idx, alt_idx}]?
                  pick = provider if res_answers[pi]
                end
              else
                pick = provider
              end
            end
            break if pick
          end
          if pick
            deps << pick
          else
            return {deps, "Dependency is not satisfiable: #{dep_or_str(alternatives)}\n"}
          end
        end
      end
      {deps, nil}
    end

    # apt.py install_recommended_packages(): resolve a deb's Recommends
    # field through the apt cache into package names for install().
    private def install_recommended_packages(recommended_packages : String, # ameba:disable Metrics/CyclomaticComplexity
                                             statuses : Hash(String, {Bool, String?, String}),
                                             candidates : Hash(String, {Bool, String?}),
                                             compare : Hash({String, String, String}, Bool)) : Array(String)
      groups = parse_dep_string(recommended_packages)
      return [] of String if groups.empty?
      result = [] of String
      groups.each do |alternatives|
        alternatives.each do |alt|
          base_name = alt.name.split(":").first
          cached, candidate = candidates[alt.name]? || {false, nil}
          next unless cached
          status = statuses[base_name]?
          if status && apt_package_installed?(status) && (installed_ver = status[1]) &&
             (oper = alt.oper) && (ver = alt.version) &&
             (compare[{installed_ver, oper, ver}]? || false)
            break
          end
          next unless candidate
          if (oper = alt.oper) && (ver = alt.version)
            next unless compare[{candidate, oper, ver}]? || false
          end
          result << alt.name
          break
        end
      end
      result
    end

    private def recommended_version_pairs(fields : Hash(String, String),
                                          statuses : Hash(String, {Bool, String?, String}),
                                          candidates : Hash(String, {Bool, String?})) : Array({String, String, String})
      pairs = [] of {String, String, String}
      parse_dep_string(fields["Recommends"]?).each do |alternatives|
        alternatives.each do |alt|
          base_name = alt.name.split(':').first
          cached, candidate = candidates[alt.name]? || {false, nil}
          next unless cached
          oper = alt.oper
          ver = alt.version
          status = statuses[base_name]?
          if status && apt_package_installed?(status) && (installed_ver = status[1]) && oper && ver
            pairs << {installed_ver, oper, ver}
          end
          if candidate && oper && ver
            pairs << {candidate, oper, ver}
          end
        end
      end
      pairs
    end

    # fail_json(**retvals) for a deps install() failure: only the keys
    # install()'s own retvals carried travel, without main()'s cache keys.
    private def deb_deps_failure(deps_result : PluginResult) : PluginResult
      has_streams = deps_result.extra.has_key?("stdout")
      unless has_streams
        return PluginResult.new(changed: false, failed: true, msg: deps_result.msg)
      end
      stdout = deps_result.extra["stdout"].as_s
      stderr = deps_result.extra["stderr"]?.try(&.as_s) || ""
      rc = deps_result.extra["rc"]?.try(&.as_i) || 1
      PluginResult.new(
        changed: false,
        failed: true,
        msg: deps_result.msg,
        stdout: stdout,
        stderr: stderr,
        rc: rc,
        stdout_lines: PluginHelpers::AnsibleSplitlines.split(stdout),
        stderr_lines: PluginHelpers::AnsibleSplitlines.split(stderr),
        key_order: ["stdout", "stderr", "rc", "failed", "msg", "stdout_lines", "stderr_lines"]
      )
    end

    # mark_installed(): optionally skip in check mode (apt.py's install()
    # gates its manual mark on `not m.check_mode`, while install_deb's
    # auto re-mark is unconditional).
    private def apt_mark_packages_failure(packages : Array(String), manual : Bool, skip_check_mode : Bool) : PluginResult?
      return nil if skip_check_mode && @check_mode
      names = packages.map { |pkg| split_name_version(pkg)[0] }.reject(&.empty?)
      return nil if names.empty?
      mark_bin = apt_mark_bin
      return nil if mark_bin.empty?
      op = manual ? "manual" : "auto"
      cmd = "#{mark_bin} #{op} #{names.map { |name| shell_single_quote(name) }.join(" ")}"
      mark_result = remote_exec(cmd)
      return nil if mark_result[:exit_code] == 0
      @omit_cache_updated = true
      PluginResult.new(
        changed: false,
        failed: true,
        msg: "Command '#{mark_bin} #{op} #{names.join(" ")}' failed.",
        stdout: mark_result[:stdout],
        stderr: mark_result[:stderr],
        rc: mark_result[:exit_code],
        stdout_lines: PluginHelpers::AnsibleSplitlines.split(mark_result[:stdout]),
        stderr_lines: PluginHelpers::AnsibleSplitlines.split(mark_result[:stderr]),
        key_order: ["stdout", "stderr", "rc", "failed", "msg", "stdout_lines", "stderr_lines"]
      )
    end

    # Real install_deb's DebPackage-construction failure: fail_json with
    # the plain kwargs-first shape ([failed, msg, changed, exception]).
    private def unable_to_install(detail : String) : PluginResult
      PluginResult.new(changed: false, failed: true, msg: "Unable to install package: #{detail}")
    end

    # Parses the control-field dump `dpkg-deb -f <deb> F1 F2 ...` prints
    # ("Name: value" lines; folded continuation lines start with
    # whitespace and join their field with a single space) into a
    # name->value map. A requested-but-absent field simply has no entry.
    private def parse_deb_control_fields(stdout : String) : Hash(String, String)
      fields = {} of String => String
      current : String? = nil
      stdout.each_line do |line|
        if (line.starts_with?(' ') || line.starts_with?('\t')) && (cur = current)
          fields[cur] = "#{fields[cur]} #{line.strip}"
        elsif (m = line.match(/^([A-Za-z0-9][A-Za-z0-9-]*):[ \t]*(.*)$/))
          current = m[1]
          fields[current.as(String)] = m[2].strip
        end
      end
      fields
    end

    # One alternative of a dependency or-group: the bare package name
    # (any :arch suffix kept verbatim) plus its optional version
    # constraint operands. Architecture lists and profile restrictions
    # are parsed past and never consulted, matching what this CLI-level
    # mirror can act on.
    private struct DebDepAlternative
      getter name : String
      getter oper : String?
      getter version : String?

      def initialize(@name, @oper, @version)
      end
    end

    # apt_pkg.parse_depends's structure: comma-separated groups, each a
    # '|' list of alternatives, each with an optional "(op version)"
    # constraint. Empty segments drop out (a trailing comma or empty
    # group is not a dependency).
    private def parse_dep_string(value : String?) : Array(Array(DebDepAlternative))
      return [] of Array(DebDepAlternative) unless value
      groups = [] of Array(DebDepAlternative)
      value.split(",").each do |group|
        alts = group.split("|").compact_map do |raw|
          s = raw.strip
          next nil if s.empty?
          name_match = s.match(/^[^\s(\[<]+/)
          next nil unless name_match
          oper : String? = nil
          version : String? = nil
          if cm = s.match(/\((<<|<=|<|>>|>=|>|=)\s+([^)]+)\)/)
            oper = cm[1]
            version = cm[2].strip
          end
          DebDepAlternative.new(name_match[0], oper, version)
        end
        groups << alts unless alts.empty?
      end
      groups
    end

    # DebPackage._satisfy_or_group's failure-string serialization of one
    # or-group: "name" or "name (oper version)", alternatives joined by
    # "|".
    private def dep_or_str(alternatives : Array(DebDepAlternative)) : String
      alternatives.map do |alternative|
        alternative.oper && alternative.version ? "#{alternative.name} (#{alternative.oper} #{alternative.version})" : alternative.name
      end.join("|")
    end

    # One batched `dpkg --compare-versions` round trip for every
    # constraint/version comparison a deb: install needs (dpkg's own
    # Debian version ordering - epoch, tilde, letter-vs-number - is not
    # reimplemented here). Each pair evaluates
    # `dpkg --compare-versions 'a' '<op>' 'b'` and answers on its own
    # "K<n>=Y/N" marker line; a pair whose dpkg invocation errors answers
    # false (the && || chain still emits the marker).
    private def dpkg_version_compares(pairs : Array({String, String, String})) : Array(Bool)
      return [] of Bool if pairs.empty?
      cmd = pairs.map_with_index do |(a, op, b), i|
        "dpkg --compare-versions #{shell_single_quote(a)} #{shell_single_quote(op)} #{shell_single_quote(b)} && echo 'K#{i}=Y' || echo 'K#{i}=N'"
      end.join("; ")
      result = remote_exec(cmd)
      answers = Array(Bool).new(pairs.size, false)
      result[:stdout].each_line do |line|
        if (m = line.match(/^K(\d+)=(Y|N)\s*$/)) && (idx = m[1].to_i) < pairs.size
          answers[idx] = m[2] == "Y"
        end
      end
      answers
    end

    private def dpkg_version_compares_map(pairs : Array({String, String, String})) : Hash({String, String, String}, Bool)
      result = {} of {String, String, String} => Bool
      unique = pairs.uniq
      answers = dpkg_version_compares(unique)
      unique.each_with_index { |pair, i| result[pair] = answers[i] }
      result
    end

    # apt-cache's per-package stanza header line ("htop:") sits at column
    # 0 and ends with a colon. An arch-qualified request is reported
    # under the bare package name (`policy libc6:amd64` prints "libc6:"),
    # which is why callers compare against the base name too.
    private def apt_policy_stanza_header(line : String) : String?
      return nil if line.empty? || line.starts_with?(' ') || line.starts_with?('\t')
      header = line.rstrip
      header.ends_with?(':') ? header.rchop(':') : nil
    end

    private def apt_policy_stanza_matches?(header : String, name : String) : Bool
      header == name || header == name.split(':').first
    end

    # One marker-echo + probe round trip per name, joined into a
    # single remote_exec; the marker lines delimit each probe's output.
    private def apt_cache_probe_cmds(marker : String, names : Array(String), cmd : String) : String
      names.map do |name|
        "echo #{shell_single_quote("#{marker} #{name}")}; #{cmd} #{shell_single_quote(name)} 2>/dev/null"
      end.join("; ")
    end

    # Batched form of #apt_candidate for the deb: dependency resolution:
    # one apt-cache policy round trip for a whole list of names, with a
    # marker line between probes. Same per-name semantics as its
    # single-name sibling: no stanza at all -> unknown (false, nil),
    # "Candidate: (none)"/empty -> known but purely virtual (true, nil),
    # otherwise (true, candidate version). Only a stanza headed by the
    # requested name answers for it: apt-cache falls back to an
    # unanchored regex when no package carries the exact name, so
    # `policy python3.6` prints libcasa-python3-6's stanza first
    # (issue #1413) and a foreign claim must not be read as the name
    # being resolvable.
    private def apt_candidates_batch(names : Array(String)) : Hash(String, {Bool, String?}) # ameba:disable Metrics/CyclomaticComplexity
      result = {} of String => {Bool, String?}
      return result if names.empty?
      memo = (@apt_candidate_memo ||= {} of String => {Bool, String?})
      policy_memo_pre = (@apt_policy_memo ||= {} of String => {Int32, String})
      uniq_names = names.uniq
      missing = uniq_names.reject { |name| memo.has_key?(name) || policy_memo_pre.has_key?(name) }
      uniq_names.each do |name|
        result[name] = memo[name] if memo.has_key?(name)
      end
      uniq_names.each do |name|
        next if result.has_key?(name)
        cached = policy_memo_pre[name]?
        next unless cached
        answer : {Bool, String?} = {false, nil}
        cached[1].each_line do |line|
          if line == "#{name}:"
            answer = {true, nil}
          elsif answer[0] && line.strip.starts_with?("Candidate:")
            version = line.strip.lchop("Candidate:").strip
            answer = {true, version.empty? || version == "(none)" ? nil : version}
            break
          end
        end
        memo[name] = answer
        result[name] = answer
      end
      return result if missing.empty?
      probes = apt_cache_probe_cmds("==KRIKRI-POLICY==", missing, "apt-cache policy")
      probe = remote_exec(probes)
      policy_memo = (@apt_policy_memo ||= {} of String => {Int32, String})
      current : String? = nil
      stanza_lines = {} of String => Array(String)
      exact = false
      probe[:stdout].each_line do |line|
        if line.starts_with?("==KRIKRI-POLICY== ")
          current = line.lchop("==KRIKRI-POLICY== ").strip
          result[current] = {false, nil}
          stanza_lines[current] = [] of String
          exact = false
        elsif cur = current
          (stanza_lines[cur] ||= [] of String) << line
          if header = apt_policy_stanza_header(line)
            exact = apt_policy_stanza_matches?(header, cur)
          elsif exact && line.strip.starts_with?("Candidate:")
            version = line.split("Candidate:")[1]?.try(&.strip) || ""
            result[cur] = {true, version.empty? || version == "(none)" ? nil : version}
          end
        end
      end
      missing.each do |name|
        memo[name] = result[name]? || {false, nil}
        policy_memo[name] = {probe[:exit_code], "#{name}:\n#{(stanza_lines[name]? || [] of String).join("\n")}"}
      end
      result
    end

    # Batched form of python-apt's get_providing_packages, for the deb:
    # dependency provider walks: one `apt-cache showpkg` round trip per
    # batch of names, marker lines between probes. Every "name version
    # (= ver)" entry under a probe's "Reverse Provides:" section yields
    # one provider name (arch-qualified entries collapse to their base
    # name, and duplicates drop out); a probe with no Reverse Provides
    # section, or with none listed, has no providers. Only the block
    # showpkg prints for the requested name itself counts - showpkg has
    # the same unanchored-regex fallback as `policy` (issue #1413), so a
    # regex-matched package's providers say nothing about the requested
    # name.
    private def apt_reverse_provides_batch(names : Array(String)) : Hash(String, Array(String))
      result = {} of String => Array(String)
      return result if names.empty?
      probes = apt_cache_probe_cmds("==KRIKRI-PROVIDES==", names, "apt-cache showpkg")
      probe = remote_exec(probes)
      current : String? = nil
      exact = false
      in_reverse = false
      probe[:stdout].each_line do |line|
        if line.starts_with?("==KRIKRI-PROVIDES== ")
          current = line.lchop("==KRIKRI-PROVIDES== ").strip
          result[current] = [] of String
          exact = false
          in_reverse = false
        elsif (cur = current) && line.starts_with?("Package: ")
          exact = apt_policy_stanza_matches?(line.lchop("Package: ").strip, cur)
          in_reverse = false
        elsif cur = current
          if line.strip == "Reverse Provides:"
            in_reverse = exact
          elsif in_reverse
            if line.strip.empty?
              in_reverse = false
            elsif provider = line.strip.split[0]?
              name = provider.split(":").first
              result[cur] << name unless result[cur].includes?(name)
            end
          end
        end
      end
      result
    end

    private def apt_install_diff(output : String) : JSON::Any
      lines = output.lines
      start = (lines.index("Resolving dependencies...") || lines.index("Reading state information...")).try(&.+(1)) || 0
      stop = (lines.index { |line| line.matches?(/^\d+ (packages )?upgraded/) }).try(&.+(1)) || lines.size
      stop = start if stop < start
      JSON.parse({"prepared" => lines[start...stop].join("\n")}.to_json)
    end

    # The policy-rc.d guard around dpkg/apt runs (prevents service
    # restarts mid-install), param-driven so both including plugins
    # (apt.cr, package.cr) share it.
    @policy_rc_d_lifecycle_error : String? = nil

    private def with_policy_rc_d(& : -> NamedTuple(exit_code: Int32, stdout: String, stderr: String)) : NamedTuple(exit_code: Int32, stdout: String, stderr: String)
      return yield if (desired_rc = @params["policy_rc_d"]?.try(&.to_i?)).nil?

      path = @params["_policy_rc_d_path"]? || "/usr/sbin/policy-rc.d"
      had_existing = remote_exec("test -e #{shell_single_quote(path)}")[:exit_code] == 0
      backup_dir : String? = nil

      if had_existing
        backup = make_policy_backup_dir
        backup_dir = backup
        move = remote_exec("mv #{shell_single_quote(path)} #{shell_single_quote(backup)}")
        if move[:exit_code] != 0
          @policy_rc_d_lifecycle_error = "Fail to move #{path} to #{backup_dir}"
          return {exit_code: 1, stdout: "", stderr: ""}
        end
      end

      write = remote_exec("printf '#!/bin/sh\nexit #{desired_rc}\n' > #{shell_single_quote(path)} && chmod 0755 #{shell_single_quote(path)}")
      if write[:exit_code] != 0
        @policy_rc_d_lifecycle_error = "Failed to create or chmod #{path}"
        return {exit_code: 1, stdout: "", stderr: ""}
      end

      inner = yield

      if backup = backup_dir
        backup_file = "#{backup}/#{File.basename(path)}"
        restore = remote_exec("mv #{shell_single_quote(backup_file)} #{shell_single_quote(path)} && rmdir #{shell_single_quote(backup)}")
        if restore[:exit_code] != 0
          @policy_rc_d_lifecycle_error = "Fail to move back #{backup_file} to #{path}"
          return {exit_code: 1, stdout: "", stderr: ""}
        end
      else
        rm = remote_exec("rm #{shell_single_quote(path)}")
        if rm[:exit_code] != 0
          @policy_rc_d_lifecycle_error = "Fail to remove #{path} (after package manipulation)"
          return {exit_code: 1, stdout: "", stderr: ""}
        end
      end

      inner
    end

    private def make_policy_backup_dir : String
      chars = "abcdefghijklmnopqrstuvwxyz0123456789_"
      loop do
        suffix = String.build(8) { |builder| 8.times { builder << chars[Random.rand(chars.size)] } }
        candidate = File.join(Dir.tempdir, "ansible#{suffix}")
        begin
          Dir.mkdir(candidate, 0o700)
          return candidate
        rescue File::Error
          next
        end
      end
    end
  end
end
