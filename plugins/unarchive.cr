#!/usr/bin/env crystal

require "json"
require "http/client"
require "uri"
require "../src/krikri/base_plugin"
require "../src/krikri/plugin_helpers/http_download"
require "../src/krikri/plugin_helpers/url_mask"
require "../src/krikri/plugin_helpers/multiext_split"
require "../src/krikri/plugin_helpers/script_remote_staging"
require "../src/krikri/py_set"

module Krikri
  # Unarchive plugin - extracts an archive into a directory. Compatible
  # with Ansible's ansible.builtin.unarchive module (verified via
  # `ansible-doc unarchive` - unlike `community.general.archive`, this one
  # does ship with ansible-core, so it's registered under
  # ansible.builtin.* like most other plugins here).
  #
  # Supported parameters:
  # - src: path to the archive (required) - a local (already-on-target)
  #   path in the common case, matching how krikri-playbook's copy:
  #   plugin already handles local-vs-remote; a plain `remote_src` param
  #   is accepted for compatibility but otherwise has no effect. If src:
  #   contains "://" (a URL), it's fetched first regardless of
  #   remote_src:'s own value - Ansible's own documented behavior
  # - dest: existing directory to extract into (required - krikri-playbook
  #   fails if it doesn't already exist, same as Ansible: this module
  #   never creates dest itself)
  # - creates: skip extraction if this path already exists (checked
  #   before doing anything else, same idempotency shortcut command:/
  #   shell: already support)
  # - exclude / include: comma-separated member paths/globs, passed
  #   straight through to tar's --exclude / zip's -x and file-list
  #   arguments - real tar/zip's own matching semantics apply (a pattern
  #   with no "/" matches by path component, one with "/" matches the
  #   literal relative path - verified against ansible-playbook,
  #   which itself just forwards these to the same underlying tools)
  # - keep_newer: don't overwrite an existing file that's newer than the
  #   archive's copy (default false)
  # - list_files: include the archive's member list in the result
  #   (default false)
  # - mode / owner / group: applied RECURSIVELY to every extracted path
  #   under dest (`chown -R`/`chgrp -R`/`chmod -R` reaching everything
  #   dest CONTAINS) - matches Ansible's behaviour
  #   (set_fs_attributes_if_different over files_in_archive plus the
  #   top-level folders, ansible#35426), even though its own return
  #   value (`mode`/`owner`/`group`/`uid`/`gid`) only ever describes
  #   dest itself. dest is never targeted as a directory; a member
  #   that resolves onto dest itself is ordinary (see
  #   apply_dest_attributes).
  #
  # Archive contents are attacker-controlled whenever src: is (a
  # remote_src archive, a downloaded URL, a release artifact from a
  # compromised build), so every path derived from a member name is
  # containment-checked against dest (see contained_member_path) and
  # never dereferenced through a symlink member:
  # - chown/chgrp run with -h (Ansible uses os.lchown), so a symlink
  #   member cannot redirect an owner:/group: change outside dest;
  # - chmod never runs against a symlink member (Ansible chmods
  #   through the link then restores the mode - net effect on the
  #   target is unchanged, so skipping reaches the same end state);
  # - members landing outside dest are dropped from BOTH the
  #   attribute pass and the zip idempotency comparison (the member
  #   LISTING still carries the raw names). extract_zip deliberately
  #   avoids -q: it would suppress the warning and nonzero exit
  #   Info-ZIP gives for `..` members, letting a hostile zip
  #   "succeed" into the attribute pass where Ansible fails the task.
  #
  # Archive type is auto-detected by attempting to read it (`tar tf`, then
  # `unzip -l`), not by file extension - matches Ansible's own
  # handler-probing approach (`can_handle_archive`), and means GNU tar's
  # own compression auto-detection handles gz/bz2/xz/plain tar uniformly
  # without needing a --format: parameter the way community.general's
  # `archive` plugin does.
  #
  # Idempotency for tar-based archives uses `tar --compare` against dest,
  # the same mechanism Ansible's TgzArchive#is_unarchived uses. For zip,
  # each member's zipinfo timestamp, size, mode and ownership are
  # compared against what is already at dest, following
  # ZipArchive#is_unarchived's own clauses (directory members and the
  # symlink TARGET check are the remaining approximations).
  #
  # - extra_opts: raw flags passed straight through to `tar` (e.g.
  #   `--strip-components=1`) AND to `unzip` for zip archives, exactly
  #   as Ansible does (unarchive.py's ZipArchive#unarchive extends
  #   `[unzip, '-o']` with extra_opts) (issue #1200).
  #
  # remote_src (default false, Ansible's own default too): a
  # controller-side src: path is transparently SCP'd to a remote scratch
  # path before this plugin ever runs (TaskExecutor#stage_unarchive_
  # remote_src, the same mechanism copy: uses); this plugin itself
  # always just reads src: from wherever it is actually executing.
  #
  # Accepted without effect (all read via the same unknown-key-tolerant
  # @params Hash every plugin already uses, so a real playbook passing
  # any of these no longer needs param-rejection tolerance from this
  # engine):
  # - `copy` - unarchive's OLDER, mutually-exclusive-with-remote_src:
  #   param spelling: `copy: true` (the default) means the same as
  #   `remote_src: false`; `copy: false` means the same as
  #   `remote_src: true`. ExecutorTaskExec#stage_unarchive_remote_src
  #   reads it for the controller-vs-target staging decision; this
  #   plugin itself never reads it (staging already resolved src: to
  #   wherever it must be read from by the time this process runs).
  # - `io_buffer_size` - sizes a manual byte-copy loop Ansible's own
  #   module uses for zip extraction; this plugin shells out to
  #   `tar`/`unzip` entirely, so there's no Crystal-side read loop for
  #   this to size
  # - `validate_certs` - only relevant to Ansible's shared
  #   controller-side URL-fetch code path; the shared HTTPDownload helper
  #   used here always validates certs (no insecure-fetch option exists here)
  # - `decrypt` (vault auto-decryption - `src` isn't read through
  #   `Vault.maybe_decrypt` here), SELinux options, `unsafe_writes`,
  #   `attributes`.
  #
  # include:/exclude: are mutually exclusive (Ansible's own
  # argument-spec validation) - giving both fails immediately.
  class UnarchivePlugin < BasePlugin
    # ansible.builtin.unarchive's `type: bool` options, in the real
    # argument-spec declaration order (ansible-doc -j
    # ansible.builtin.unarchive). Validated at module setup by
    # BasePlugin#validate_bool_params! - see its block comment for the
    # real-Ansible semantics and message wording.
    protected def bool_params : Array(String)
      %w[copy decrypt keep_newer list_files remote_src unsafe_writes validate_certs]
    end

    MAX_REDIRECTS = 10

    def execute : PluginResult
      @zip_effective_excludes = nil
      src_param = @params["src"]?
      dest_param = @params["dest"]?
      unless src_param && dest_param
        return PluginResult.new(changed: false, failed: true, msg: "missing required argument: src and dest are both required")
      end
      dest = expand_tilde(dest_param)

      if result = creates_skip_result
        return result
      end

      if result = uri_src_refusal_result
        return result
      end

      # A URL src: with remote_src: true is fetched here, inside the
      # module (Ansible documents the combination) - but only after
      # the action plugin's dest gate below passes, so a missing dest
      # reports the dest error, not a download failure (issue #1255).
      #
      # This gate is ActionBase._remote_expand_user's (`echo ~<user>`,
      # the passwd home, never $HOME); the module below re-expands the
      # RAW dest with expanduser ($HOME), and the two can disagree
      # (issue #3106).
      gate_dest = remote_expand_tilde(dest_param)
      unless remote_dir_exists?(gate_dest)
        # real: AnsibleActionFail in the controller-side action plugin - a bare
        # "Task failed: <msg>" block with no "Module failed." segment
        return PluginResult.new(changed: false, failed: true, msg: "dest '#{gate_dest}' must be an existing dir", _ansible_action_level: true,
          # Ansible's unarchive action-failure order (unarchive.cr's plugin
          # binary does not link base_action_plugin.cr, so the shared
          # Krikri::FAILED_KEY_ORDER_EXCEPTION_FIRST list is spelled out).
          key_order: ["failed", "exception", "msg", "changed"])
      end

      # AnsibleModule validates its argument spec (types, mutually
      # exclusive include/exclude, unsupported params) at module setup,
      # after the action plugin's gates and before main() touches src.
      validate_bool_params!

      if @params["include"]? && @params["exclude"]?
        return PluginResult.new(changed: false, failed: true, msg: "parameters are mutually exclusive: include|exclude")
      end

      # The module's own src is a type: path arg, so AnsibleModule
      # re-expands it with check_type_path (os.path.expanduser of
      # os.path.expandvars) before main() looks at it - a `~/x` src with
      # remote_src: true resolves against $HOME and every failure message
      # names the EXPANDED value ("Source '<HOME>/x' does not exist",
      # verified vs 2.21.6 in the #3106 matrix).
      module_src = expand_tilde(expand_dollar_vars(src_param))

      resolved = resolve_src(module_src)
      if resolved.is_a?(PluginResult)
        return with_relative_dest_warning(resolved, dest)
      end

      src, tmp_download_path = resolved

      if error = validate_src(src)
        # The source failure is the module's own failure - a plain module-level
        # result, which the executor's retry loop treats like any other
        # module failure (Ansible retries it too).
        result = PluginResult.new(changed: false, failed: true, msg: error)
        return with_relative_dest_warning(result, dest)
      end

      src = command_dest(src)
      if size_error = validate_src_size(src)
        result = PluginResult.new(changed: false, failed: true, msg: size_error)
        return with_relative_dest_warning(result, dest)
      end

      original_src = src
      src = stage_controller_src(src)

      # The module body's own dest check (unarchive.py main(): `if not
      # os.path.isdir(b_dest)`) - reachable only after the action gate
      # above passed, i.e. when the two expansions disagree (see
      # #dest_not_a_directory_result).
      if result = dest_not_a_directory_result(dest)
        return result
      end

      begin
        with_relative_dest_warning(run(src, dest), dest)
      ensure
        cleanup_after_unarchive(tmp_download_path, original_src, src)
      end
    end

    # Ansible's module warns on every result IT produces (success or
    # module-level failure) when dest is relative; gated failures
    # (action-plugin level, creates:-skip, bool validation) never
    # carry it. The resolved path is command_dest(dest).
    private def relative_dest_warning(dest : String) : String?
      return nil if dest.starts_with?("/")
      "Relative destination path '#{dest}' was resolved to absolute path '#{command_dest(dest)}'."
    end

    private def with_relative_dest_warning(res : PluginResult, dest : String) : PluginResult
      return res if res.failed? && Krikri::ModuleCrashWording.crash_msg?(res.msg)
      if warning = relative_dest_warning(dest)
        res.extra["warnings"] = JSON.parse([warning].to_json)
      end
      res
    end

    # Real unarchive's main() derives b_dest = os.path.abspath(dest) once
    # and hands THAT to the handler, while res_args (and every fail_json
    # message) keeps the raw dest param - so a `dest: /usr/bin/` task
    # reports "dest": "/usr/bin/" yet runs tar with `-C /usr/bin` and
    # unzip with `-d /usr/bin`. os.path.abspath is purely lexical (it
    # never resolves symlinks), which is exactly File.expand_path plus
    # Path#normalize (Crystal's expand_path keeps a trailing slash, which
    # abspath drops), and it also anchors a relative dest absolutely.
    # Found via opsta.etcd (issue #993).
    private def command_dest(dest : String) : String
      Path[File.expand_path(dest)].normalize.to_s
    end

    private def creates_skip_result : PluginResult?
      creates = @params["creates"]? || return nil
      # ActionBase._remote_expand_user on creates too (the passwd home,
      # not $HOME) - a `creates: "~/x"` marker file under $HOME does NOT
      # stop real's run when the passwd home lacks it (#3106 matrix:
      # real changed where this engine skipped).
      expanded_creates = remote_expand_tilde(creates)
      return nil unless remote_file_exists?(expanded_creates) || remote_dir_exists?(expanded_creates)

      # skipped: true - finish_single_task turns this into Ansible's
      # "skipping: [host]" display + skipped= accounting.
      PluginResult.new(changed: false, failed: false, msg: "skipped, since #{expanded_creates} exists", skipped: true)
    end

    # The action plugin refuses a URI src when remote_src is falsy,
    # BEFORE its dest gate and after its creates: short-circuit -
    # hence this placement in execute. mask_url covers any
    # credentials (issue #3106).
    private def uri_src_refusal_result : PluginResult?
      raw_src = @params["src"]?
      return nil if remote_src_param? || raw_src.nil? || !raw_src.includes?("://")

      PluginResult.new(changed: false, failed: true,
        msg: "Unsupported option, an URI src (#{PluginHelpers::UrlMask.mask(raw_src)}) is only supported when remote_src is True",
        _ansible_action_level: true,
        # Ansible's unarchive action-failure order (unarchive.cr's plugin
        # binary does not link base_action_plugin.cr, so the shared
        # Krikri::FAILED_KEY_ORDER_EXCEPTION_FIRST list is spelled out).
        key_order: ["failed", "exception", "msg", "changed"])
    end

    # The module body's own dest check (os.path.isdir over the
    # expanduser-expanded abspath) - reachable only when the action
    # gate's passwd-home expansion and this $HOME expansion disagree
    # (issue #3106). main() warns on a relative dest before this
    # check, so the failure carries that warning too.
    private def dest_not_a_directory_result(dest : String) : PluginResult?
      return nil if remote_dir_exists?(command_dest(dest))

      result = PluginResult.new(changed: false, failed: true, msg: "Destination '#{dest}' is not a directory")
      with_relative_dest_warning(result, dest)
    end

    # Returns {src, tmp_download_path} on success, or a failed
    # PluginResult when a URL src: failed to download.
    private def resolve_src(src : String) : PluginResult | {String, String?}
      # fetch_file dispatches on '://' in src (any scheme): a `file://`
      # src is served by urllib's FileHandler into the module tmpdir
      # like any other download (issue #3106).
      return {src, nil} unless src.includes?("://")

      # Ansible downloads URL srcs into its module tmpdir and echoes
      # that staged path back as `src`, so stage in the same shape
      # (copy.cr's staged_src_echo). The file is pre-created
      # O_EXCL + 0600 so a planted symlink at the path fails loudly
      # instead of being written through.
      tmpdir = expand_tilde("~/.ansible/tmp/ansible-tmp-#{sprintf("%.7f", Time.local.to_unix_f)}-#{Process.pid}-#{Random.rand(100_000_000_000_000..999_999_999_999_999)}")
      Dir.mkdir_p(tmpdir, mode: 0o700)

      # fetch_file names the staged tempfile after the URL basename's
      # last two suffix components (_split_multiext, count=2), not
      # os.path.splitext; the staged path is echoed as `src`, so the
      # shape is visible output.
      basename = File.basename(URI.parse(src).path || src)
      stem, ext = UnarchivePlugin.split_multiext(basename)

      tmp_download_path = create_staged_download(tmpdir, stem, ext)
      unless tmp_download_path
        # Best-effort cleanup: a failed delete must not mask this failure.
        best_effort_rmdir(tmpdir)
        return PluginResult.new(changed: false, failed: true,
          msg: Krikri.unarchive_source_failure_message(src, remote_src: false, detail: "unable to create a temporary file"))
      end

      begin
        PluginHelpers::HTTPDownload.download(src, tmp_download_path, download_options)
      rescue ex
        # Best-effort cleanup: a failed delete must not mask the download failure.
        best_effort_delete(tmp_download_path)
        best_effort_rmdir(tmpdir)
        # fetch_file masks the url through mask_url before quoting it.
        return PluginResult.new(changed: false, failed: true, msg: "Failure downloading #{PluginHelpers::UrlMask.mask(src)}, #{download_failure_detail(ex)}")
      end
      {tmp_download_path, tmp_download_path}
    end

    private def download_options : PluginHelpers::HTTPDownload::Options
      PluginHelpers::HTTPDownload::Options.new(
        max_redirects: MAX_REDIRECTS,
        connect_timeout: 15.seconds,
        read_timeout: 30.seconds,
        headers: HTTP::Headers{"User-Agent" => "ansible-httpget"},
        verify_tls: true?(@params["validate_certs"]?, default: true),
        follows_308_redirect: PluginHelpers::UrllibRedirect.follows_308_for(@vars),
      )
    end

    # fetch_file (unarchive.py) interpolates fetch_url's info['msg']
    # verbatim into "Failure downloading <url>, <msg>" - a UrlError,
    # ConnectionFailure or HttpError carries exactly that text. A
    # ContentCopy failure happens after fetch_url already returned, so
    # there's no info['msg'] to use; the exception's own message is the
    # closest honest detail available.
    private def download_failure_detail(ex : Exception) : String
      if ex.is_a?(PluginHelpers::HTTPDownload::FetchError)
        case ex.kind
        when .url_error?, .connection_failure?, .http_error?
          return ex.info_msg
        end
      end
      ex.message || ex.class.name
    end

    # fetch_file's _split_multiext(name, min=3, max=4, count=2), kept as
    # a public class method so the algorithm is reachable from a unit
    # test; the implementation lives in PluginHelpers::MultiextSplit
    # (own file - a spec can't require this one without hitting its
    # STDIN entry point).
    def self.split_multiext(name : String) : {String, String}
      PluginHelpers::MultiextSplit.split(name)
    end

    # Python tempfile.mkstemp naming (stem prefix, ext suffix, 8 random
    # lowercase-alnum chars) pre-created O_EXCL/0600 inside tmpdir -
    # mkstemp retries on an existing name, so the loop does too. Raw
    # LibC.open because Crystal's File.open mode strings have no
    # exclusive-creation form (the stdlib's own mktemp opens the same
    # way).
    private def create_staged_download(tmpdir : String, stem : String, ext : String) : String?
      10.times do
        suffix = String.build(8) do |builder|
          8.times { builder << "abcdefghijklmnopqrstuvwxyz0123456789"[Random.rand(36)] }
        end
        candidate = File.join(tmpdir, "#{stem}#{suffix}#{ext}")
        fd = LibC.open(candidate, LibC::O_WRONLY | LibC::O_CREAT | LibC::O_EXCL, 0o600)
        next if fd == -1 # typically EEXIST - retry on a fresh name
        LibC.close(fd)
        return candidate
      end
      nil
    end

    # The MODULE's own source check, run only after the action
    # plugin's dest gate passed; its failure is an ordinary module
    # failure (which Ansible's executor retries). A missing src is
    # worded by unarchive.py's main() on remote_src ('failed to
    # transfer' when falsy, 'does not exist' when truthy) via
    # Krikri.unarchive_source_failure_message (issue #997).
    private def validate_src(src : String) : String?
      unless remote_file_exists?(src)
        return Krikri.unarchive_source_failure_message(src, remote_src_param?)
      end
      readable = remote_exec("test -r #{shell_single_quote(src)}")
      return "Source '#{src}' not readable" unless readable[:exit_code] == 0
      nil
    end

    # unarchive.py main()'s zero-size guard, run on the abspath()ed src.
    private def validate_src_size(src : String) : String?
      File.size(src) == 0 ? "Invalid archive '#{src}', the file is 0 bytes" : nil
    rescue ex
      "Source '#{src}' not readable, #{ex.message}"
    end

    # remote_src as the MODULE sees it, after the action plugin
    # rewrites the older `copy:` spelling into it (inverted:
    # `copy: no` means remote_src: true), read through
    # boolean(strict=False) - anything not explicitly true is falsy.
    # krikri has no action layer to do that rewrite
    # (stage_unarchive_remote_src only decides whether to stage), so
    # it happens here.
    private def remote_src_param? : Bool
      if copy = @params["copy"]?
        return !true?(copy)
      end
      true?(@params["remote_src"]?)
    end

    # Best-effort removal for cleanup paths only: the caller already
    # has its result, so a delete that fails (missing, permission,
    # non-empty dir, invalid UTF-8 path) must not change it.
    # File::Error covers missing, permission and non-empty-dir
    # removals; IO::Error is what File.delete on a directory raises
    # on some platforms; ArgumentError is what path String/shell
    # work on invalid UTF-8 raises.
    private def best_effort_delete(path : String) : Nil
      File.delete(path)
    rescue File::Error | IO::Error | ArgumentError
      nil
    end

    private def best_effort_rmdir(path : String) : Nil
      Dir.delete(path)
    rescue File::Error | IO::Error | ArgumentError
      nil
    end

    private def cleanup_after_unarchive(tmp_download_path : String?, original_src : String, src : String) : Nil
      if tmp_download_path
        best_effort_delete(tmp_download_path) if File.exists?(tmp_download_path)
        # resolve_src staged the URL download inside the ansible-tmp
        # module dir it created; drop that dir too once the file is
        # gone (rmdir only succeeds when empty, so best-effort is safe).
        tmpdir = File.dirname(tmp_download_path)
        if File.basename(tmpdir).starts_with?("ansible-tmp-")
          best_effort_rmdir(tmpdir)
        end
      end
      # __cleanup_after_unarchive - set by TaskExecutor when src:
      # named a controller-side path that was SCP'd here. Best-effort.
      if @params["__cleanup_after_unarchive"]? == "true"
        best_effort_delete(original_src)
      end
      # stage_controller_src's own ansible-tmp staging copy, never the
      # role's controller file itself (original_src == src then).
      unless src == original_src
        best_effort_delete(src)
        staged_dir = File.dirname(src)
        best_effort_rmdir(staged_dir) if File.basename(staged_dir).starts_with?("ansible-tmp-")
      end
    end

    private def check_mode? : Bool
      true?(@params["_ansible_check_mode"]?)
    end

    @zip_handler_class_cache = {} of String => String
    @tar_handler_class_cache = {} of String => String
    @tar_gnu_cache : {Bool, String?}? = nil

    @bin_path_cache = {} of String => String?

    private def find_bin_path(name : String) : String?
      return @bin_path_cache[name] if @bin_path_cache.has_key?(name)
      out = remote_exec("command -v #{shell_single_quote(name)} 2> /dev/null")
      path = out[:stdout].strip
      @bin_path_cache[name] = out[:exit_code] == 0 && !path.empty? ? path : nil
    end

    # The class name real's pick_handler would land on for a zip, or nil
    # when neither ZipArchive nor ZipZArchive can handle the archive.
    private def zip_handler_available(src : String) : String?
      unzip = find_bin_path("unzip") || return nil
      listing_ok = remote_exec("#{shell_single_quote(unzip)} -l #{shell_single_quote(src)}")[:exit_code] == 0
      if listing_ok && find_bin_path("zipinfo")
        return "ZipArchive"
      end
      return nil unless listing_ok
      zl = remote_exec("#{shell_single_quote(unzip)} -Zl")
      zl[:stdout].downcase.includes?("zipinfo") ? "ZipZArchive" : nil
    end

    private def gnu_tar_check(tar : String) : {Bool, String?}
      if cached = @tar_gnu_cache
        return cached
      end
      out = remote_exec("#{shell_single_quote(tar)} --version")
      text = out[:stdout]
      tar_type = if text.starts_with?("bsdtar")
                   "bsd"
                 elsif text.starts_with?("tar") && text.includes?("GNU")
                   "gnu"
                 end
      @tar_gnu_cache = if tar_type == "gnu"
                         {true, nil}
                       else
                         {false, %(Command "#{tar}" detected as tar type #{tar_type || "None"}. GNU tar required.)}
                       end
    end

    private record TarListProbe, exit_code : Int32, stderr : String, members : Array(String)

    private def tar_list_probe(tar : String, flag : String, src : String, dest : String,
                               extra_opts : Array(String), excludes : Array(String), include_files : Array(String)) : TarListProbe
      argv = [tar, "--list", "-C", command_dest(dest)]
      argv << flag unless flag.empty?
      unless extra_opts.empty?
        argv << "--show-transformed-names"
        argv.concat(extra_opts)
      end
      excludes.each { |pattern| argv << "--exclude=#{pattern.rstrip('/')}" }
      argv << "-f" << src
      argv.concat(include_files)
      result = remote_exec(tar_shell(argv))
      members = [] of String
      result[:stdout].each_line do |line|
        next if line.empty?
        name = line
        name = name.size > 1 ? name[1..] : "" if name.starts_with?('/')
        next if excludes.any? { |pattern| member_matches_any_pattern?([pattern.rstrip('/')], name, false) }
        members << name
      end
      TarListProbe.new(exit_code: result[:exit_code], stderr: result[:stderr], members: members)
    end

    # Probe results from detect_handler, keyed by (src, flag, tar
    # path, extra_opts, excludes, include_files), so the failure path
    # reuses the same exit code and stderr instead of re-running the
    # five `tar --list` probes and possibly disagreeing with itself
    # (#3453).
    @tar_probe_cache = {} of String => TarListProbe

    private def tar_list_probe_cached(tar : String, flag : String, src : String, dest : String,
                                      extra_opts : Array(String), excludes : Array(String), include_files : Array(String)) : TarListProbe
      key = "#{src}\0#{flag}\0#{tar}\0#{extra_opts.join("\0")}\0#{excludes.join("\0")}\0#{include_files.join("\0")}"
      cached = @tar_probe_cache[key]?
      return cached if cached
      probe = tar_list_probe(tar, flag, src, dest, extra_opts, excludes, include_files)
      @tar_probe_cache[key] = probe
      probe
    end

    private def detect_handler(src : String, dest : String) : Symbol?
      if zip_class = zip_handler_available(src)
        @zip_handler_class_cache[src] = zip_class
        return :zip
      end
      tar = tar_bin || return nil
      gnu, _ = gnu_tar_check(tar)
      return nil unless gnu
      extra_opts = parse_list_param(@params["extra_opts"]?)
      excludes = parse_list_param(@params["exclude"]?)
      include_files = parse_list_param(@params["include"]?)
      {"-z" => "TgzArchive", "" => "TarArchive", "-j" => "TarBzipArchive",
       "-J" => "TarXzArchive", "--use-compress-program=zstd" => "TarZstdArchive"}.each do |flag, class_name|
        probe = tar_list_probe_cached(tar, flag, src, dest, extra_opts, excludes, include_files)
        next unless probe.exit_code == 0 && !probe.members.empty?
        @tar_handler_class_cache[src] = class_name
        @tar_zipflag_cache[src] = flag.empty? ? nil : flag
        return :tar
      end
      nil
    end

    # The CLASS NAME real's pick_handler hands back as
    # res_args['handler']. This engine models the tar family as one
    # :tar handler, and the class name follows its forced-gzip trial
    # (tar_zipflag): TgzArchive exactly when a forced-gzip listing
    # succeeds, TarArchive otherwise - a plain .tar is never
    # TgzArchive (issue #2650). GNU tar auto-detects compression on
    # read, so .tar.bz2/.tar.xz also land on TarArchive.
    private def handler_class_name(src : String, handler : Symbol) : String
      if handler == :zip
        return @zip_handler_class_cache[src]? || zip_handler_available(src) || "ZipArchive"
      end
      @tar_handler_class_cache[src]? || (tar_zipflag(src) ? "TgzArchive" : "TarArchive")
    end

    # pick_handler tries [ZipArchive, ZipZArchive, TgzArchive,
    # TarArchive, TarBzip, TarXz, TarZstd] and collects one reason
    # per failed handler, de-duplicated (real collects into a Python
    # set, so even real-vs-real ordering shuffles; handler order
    # with duplicates dropped is the stable replica). Two shapes:
    # missing binaries report ONLY the actually-missing names joined
    # by "' or '" (the tar-family spelling has no trailing period);
    # a failed listing probe reports 'Command "<path>" could not
    # handle archive: <stderr>' (tar probes prefixed 'Unable to list
    # files in the archive: ').
    private def handler_failure_reasons(src : String, dest : String) : Array(String) # ameba:disable Metrics/CyclomaticComplexity
      reasons = [] of String
      unzip = find_bin_path("unzip")
      zipinfo = find_bin_path("zipinfo")
      # One `unzip -l` probe serves both zip handlers' reasons.
      listing = unzip ? remote_exec("#{shell_single_quote(unzip)} -l #{shell_single_quote(src)}") : nil

      unless unzip && zipinfo
        missing = [] of String
        missing << "unzip" unless unzip
        missing << "zipinfo" unless zipinfo
        reasons << "Unable to find required '#{missing.join("' or '")}' binary in the path."
      end

      if unzip && (probe = listing)
        if probe[:exit_code] != 0
          reasons << %(Command "#{unzip}" could not handle archive: #{probe[:stderr]})
        else
          zl = remote_exec("#{shell_single_quote(unzip)} -Zl")
          unless zl[:stdout].downcase.includes?("zipinfo")
            reasons << %(Command "unzip -Z" could not handle archive: #{zl[:stderr]})
          end
        end
      else
        reasons << "Unable to find required 'unzip' or 'unzip' binary in the path."
      end

      extra_opts = parse_list_param(@params["extra_opts"]?)
      excludes = parse_list_param(@params["exclude"]?)
      include_files = parse_list_param(@params["include"]?)
      tar_path = find_bin_path("gtar") || find_bin_path("tar")
      if tar_path
        gnu, detected_reason = gnu_tar_check(tar_path)
        if gnu
          ["-z", "", "-j", "-J", "--use-compress-program=zstd"].each do |flag|
            probe = tar_list_probe_cached(tar_path, flag, src, dest, extra_opts, excludes, include_files)
            if probe.exit_code != 0
              reasons << %(Command "#{tar_path}" could not handle archive: Unable to list files in the archive: #{probe.stderr})
            elsif probe.members.empty?
              reasons << %(Command "#{tar_path}" found no files in archive. Empty archive files are not supported.)
            end
          end
        elsif reason = detected_reason
          reasons << reason
        end
      else
        reasons << "Unable to find required 'gtar' or 'tar' binary in the path"
      end
      reasons = Krikri::PyHash.fixed_seed? ? Krikri::PySet(String).from(reasons).to_a : reasons.uniq
      reasons
    end

    # Ansible's action plugin copies a controller-side src: into
    # `join_path(shell.tmpdir, 'source')` and hands the MODULE that
    # path, so everything the module prints (src, extract_results.cmd,
    # failure heads) names the staged copy (issues #112, #2314). By
    # now the bytes are either krikri's uploaded scratch copy
    # (__cleanup_after_unarchive, safe to consume) or the role's
    # controller file on a local connection (must survive, so it is
    # copied); __original_src_basename marks both.
    private def stage_controller_src(src : String) : String
      return src unless @params["__original_src_basename"]?
      tmpdir = expand_tilde("~/.ansible/tmp/#{PluginHelpers::ScriptRemoteStaging.tmp_dir_name}")
      staged = File.join(tmpdir, "source")
      begin
        Dir.mkdir_p(tmpdir, mode: 0o700)
        # Only krikri's own uploaded scratch copy may be consumed; the local
        # connection's src is the role's controller-side file.
        File.copy(src, staged) unless @params["__cleanup_after_unarchive"]? == "true" && move_source(src, staged)
        staged
      rescue File::Error | IO::Error | ArgumentError
        # Best effort: a home krikri cannot write to (permission,
        # missing parent, read-only fs, invalid UTF-8 path) still
        # extracts from wherever the bytes already are, as it did
        # before. Other exceptions are programming errors.
        best_effort_delete(staged)
        src
      end
    end

    # Rename first (same-filesystem fast path); a cross-device rename
    # raises File::Error, in which case the caller copies instead.
    # File::Error also covers a missing src or permission failure.
    private def move_source(from : String, to : String) : Bool
      File.rename(from, to)
      true
    rescue File::Error | IO::Error | ArgumentError
      false
    end

    # A list param arrives comma-joined (a literal YAML list, via
    # #stringify_value in
    # playbook_parser/module_params.cr) or as a JSON-array string
    # (a whole-value `{{ list_var }}` template resolved to an Array
    # and rendered by VariableLookup#format_value). Splitting the
    # JSON form on "," produced garbage elements that broke the tar
    # command lines and silently skipped extraction (prometheus.
    # prometheus.node_exporter).
    private def parse_list_param(raw : String?) : Array(String)
      return [] of String unless raw
      if raw.starts_with?('[')
        # Only a malformed JSON array gets the comma-split fallback;
        # a type mismatch (a JSON array of non-strings) raises
        # JSON::ParseException too and falls through the same way.
        begin
          parsed = Array(String).from_json(raw)
          return parsed
        rescue JSON::ParseException | ArgumentError
        end
        # ONLY valid JSON - never a Python-repr repair: a value that
        # merely looks like a container is a plain STRING in
        # ansible-core (native typing needs the template's whole AST
        # to be one output node; cf. apt.cr's parse_package_names).
        # Anything else falls through to the comma split, matching
        # Ansible's comma-split of a plain string list param.
      end
      raw.split(",").map(&.strip).reject(&.empty?)
    end

    private def run(src : String, dest : String) : PluginResult
      if skip = check_mode_skip_result(src)
        return skip
      end
      handler = detect_handler(src, dest)
      return handler_missing_result(src, dest) unless handler
      extract_and_report(src, dest, handler)
    end

    # Check mode never reaches extraction, and for the tar family
    # never reads the archive: pick_handler instantiates TgzArchive
    # (or any Tar* subclass) before the "Failed to find handler"
    # failure, and its __init__ exits skipped=True under --check.
    # So ANY archive the zip handlers cannot claim is a plain skip
    # under --check (issue #1054).
    private def check_mode_skip_result(src : String) : PluginResult?
      return nil unless check_mode? && zip_handler_available(src).nil?
      PluginResult.new(changed: false, failed: false, skipped: true,
        msg: "remote module (ansible.legacy.unarchive) does not support check mode when using gtar")
    end

    private def extract_and_report(src : String, dest : String, handler : Symbol) : PluginResult # ameba:disable Metrics/CyclomaticComplexity
      exclude = parse_list_param(@params["exclude"]?)
      include_files = parse_list_param(@params["include"]?)
      keep_newer = true?(@params["keep_newer"]?, default: false)
      list_files = true?(@params["list_files"]?, default: false)
      # extra_opts: raw flags passed straight through to `tar`
      # (e.g. `--strip-components=1`), as Ansible documents.
      extra_opts = parse_list_param(@params["extra_opts"]?)

      outcome = extract_if_changed(src, dest, handler, exclude, include_files, keep_newer, extra_opts)
      if failure = outcome[:failure]
        return failure
      end
      changed = outcome[:changed]
      extract_results = outcome[:extract_results]
      diff = outcome[:diff]

      # The owner/group/mode pass is gated `and not module.check_mode` in
      # real's main() - under --check it neither touches the extracted
      # paths nor ORs its fixups into `changed`.
      unless check_mode?
        if attr = apply_dest_attributes(dest, handler, src)
          if exploded = attr[:exploded]
            return exploded_file_failure(dest, src, handler, extract_results, changed || attr[:changed], exploded)
          end
          if error = attr[:error]
            return error
          end
          # Real ORs every attribute fixup into the reported changed flag
          # (set_fs_attributes_if_different's return value) - see
          # apply_dest_attributes for why this must be able to flip a
          # clean tar --diff to changed.
          changed = changed || attr[:changed]
        end
      end
      stat_fields = dest_stat_fields(dest)

      # res_args['files'] IS handler.files_in_archive - the filtered,
      # --show-transformed-names list the attribute pass walks - so
      # list_files reports that same list, not the raw archive
      # (issue #2650).
      files = list_files ? attribute_member_names(handler, src) : nil

      # Result key order is real's res_args order: handler, dest,
      # src, extract_results (changed path only), changed, diff,
      # files (only with list_files - real omits the key entirely
      # otherwise, issue #3106), then add_path_info's
      # uid/gid/owner/group/mode/state/secontext/size block.
      plugin_result = PluginResult.new(
        changed: changed,
        failed: false,
        msg: "",
        src: src,
        dest: dest,
        handler: handler_class_name(src, handler),
        state: stat_fields[:state],
        size: stat_fields[:size],
        uid: stat_fields[:uid],
        gid: stat_fields[:gid],
        owner: stat_fields[:owner],
        group: stat_fields[:group],
        mode: stat_fields[:mode],
        key_order: %w[handler dest src extract_results changed diff files uid gid owner group mode state secontext size]
      )
      plugin_result.extra["diff"] = JSON.parse({"prepared" => diff}.to_json) if diff && !diff.empty?
      plugin_result.extra["files"] = JSON.parse(files.to_json) if files
      plugin_result.extra["extract_results"] = extract_results if extract_results
      plugin_result
    end

    private def handler_missing_result(src : String, dest : String) : PluginResult
      # Real composes 'Failed to find handler for "<src>". Make sure
      # the required command to extract the file is installed.' plus
      # one reason per failed handler, duplicates dropped (real's
      # Python-set ordering shuffles run to run). *src* is already
      # the staged copy for a controller-side src: (see
      # stage_controller_src).
      head = %(Failed to find handler for "#{src}". Make sure the required command to extract the file is installed.)
      reasons = handler_failure_reasons(src, dest)
      msg = reasons.empty? ? head : "#{head}\n#{reasons.join("\n")}"
      PluginResult.new(changed: false, failed: true, msg: msg)
    end

    private def extract_if_changed(src : String, dest : String, handler : Symbol, exclude : Array(String), include_files : Array(String), keep_newer : Bool, extra_opts : Array(String)) : NamedTuple(changed: Bool, extract_results: JSON::Any?, failure: PluginResult?, diff: String?)
      diff = nil
      effective_exclude = exclude
      if handler == :tar
        changed = tar_changed?(src, dest, exclude, include_files, keep_newer, extra_opts)
      else
        inspection = inspect_zip(src, dest, exclude, include_files, keep_newer)
        if failure = inspection.failure
          return {changed: true, extract_results: nil, failure: failure, diff: nil}
        end
        changed = inspection.changed
        diff = inspection.diff
        effective_exclude = inspection.excludes
        @zip_effective_excludes = effective_exclude
      end
      return {changed: changed, extract_results: nil, failure: nil, diff: diff} unless changed
      # Check mode reports the verdict only: real's main() sets
      # `res_args['changed'] = not check_results['unarchived']` and never
      # calls handler.unarchive(), so the would-be extraction command and
      # its extract_results are absent from the result entirely (only the
      # non-check changed path adds them).
      return {changed: changed, extract_results: nil, failure: nil, diff: diff} if check_mode?

      extraction = handler == :tar ? extract_tar(src, dest, exclude, include_files, keep_newer, extra_opts) : extract_zip(src, dest, effective_exclude, include_files, keep_newer, extra_opts)
      # Real collects the handler's {cmd, rc, out, err} into res_args
      # BEFORE reporting, so the same dict rides the success result
      # and the fail_json failure.
      extract_results = JSON.parse({
        cmd: extraction[:cmd],
        rc:  extraction[:exit_code],
        out: extraction[:stdout],
        err: extraction[:stderr],
      }.to_json)
      unless extraction[:exit_code] == 0
        # Real's fatal result is fail_json(msg=..., **res_args) with
        # res_args = {handler, dest, src, extract_results}; the
        # displayed fatal JSON (the stdout callback key-sorts and
        # strips failed/exception) then reads changed, dest,
        # extract_results, handler, msg, src.
        return {changed: true, extract_results: extract_results, failure: extraction_failure_result(src, dest, handler, extract_results), diff: nil}
      end
      {changed: true, extract_results: extract_results, failure: nil, diff: diff}
    end

    private def extraction_failure_result(src : String, dest : String, handler : Symbol, extract_results : JSON::Any) : PluginResult
      # Real's fail_json runs add_path_info over the result, so the
      # fatal output also carries dest's stat fields (issue #528) -
      # the same block the success path carries (dest is guaranteed
      # an existing directory by the earlier gate, or a symlink to
      # one, which that block states as the link it lstats).
      stat_fields = dest_stat_fields(dest)
      PluginResult.new(
        changed: false,
        failed: true,
        msg: "failed to unpack #{src} to #{dest}",
        handler: handler_class_name(src, handler),
        dest: dest,
        src: src,
        extract_results: extract_results,
        state: stat_fields[:state],
        size: stat_fields[:size],
        uid: stat_fields[:uid],
        gid: stat_fields[:gid],
        owner: stat_fields[:owner],
        group: stat_fields[:group],
        mode: stat_fields[:mode],
        key_order: %w[handler dest src extract_results failed msg exception changed uid gid owner group mode state size]
      )
    end

    # Memoized per src: one module run lists the same archive via
    # stripped_member_paths, top_folder_paths and (with list_files)
    # the result, and the archive cannot change between those.
    @members_cache = {} of String => Array(String)

    private def members(handler : Symbol, src : String) : Array(String)
      cached = @members_cache[src]?
      return cached if cached
      cmd = handler == :tar ? "tar tf #{shell_single_quote(src)}" : "unzip -Z1 #{shell_single_quote(src)}"
      @members_cache[src] = remote_exec(cmd)[:stdout].split("\n").map(&.strip).reject(&.empty?)
    end

    # Real resolves tar via get_bin_path('gtar') with a 'tar' fallback
    # (always ABSOLUTE) and runs every tar command with that argv[0],
    # so reported cmds and tar's own stderr carry "/usr/bin/tar"
    # (issue #528).
    @tar_bin_resolved = false
    @tar_bin_value : String? = nil

    private def tar_bin : String?
      return @tar_bin_value if @tar_bin_resolved
      @tar_bin_resolved = true
      out = remote_exec("command -v gtar 2>/dev/null || command -v tar 2>/dev/null")
      path = out[:stdout].strip
      @tar_bin_value = out[:exit_code] == 0 && !path.empty? ? path : nil
    end

    # Real picks the tar flavour by TRIAL (TgzArchive before
    # TarArchive, each probing with its own zipflag): -z rides the
    # --diff/--extract commands exactly when a forced-gzip listing
    # (`tar tzf`) succeeds - a plain .tar must NOT get -z, or
    # is_unarchived reads the failure as "nothing differs" and
    # extraction is skipped. Memoized per src.
    @tar_zipflag_cache = {} of String => String?
    @system_umask : Int32?

    private def tar_zipflag(src : String) : String?
      return @tar_zipflag_cache[src] if @tar_zipflag_cache.has_key?(src)
      tar = tar_bin || "tar"
      flag = remote_exec("#{shell_single_quote(tar)} tzf #{shell_single_quote(src)} > /dev/null 2>&1")[:exit_code] == 0 ? "-z" : nil
      @tar_zipflag_cache[src] = flag
      flag
    end

    # Real's TgzArchive builds ONE argv list shared by is_unarchived
    # (--diff) and unarchive (--extract): [tar, <op>, -C, dest,
    # <zipflag>] then --show-transformed-names + extra_opts (only
    # when non-empty), --owner=/--group=, --keep-newer-files, the
    # --exclude= patterns, -f src and the include_files operands.
    # extract_results.cmd IS that list (a JSON array, issue #528),
    # so it is built once here and shell-quoted only at the
    # remote_exec boundary.
    #
    # A task-given owner:/group: goes straight to tar
    # (--owner=/--group=) so ownership is applied AT EXTRACTION -
    # including intermediate directories tar synthesizes that the
    # archive listing never mentions (the post-extraction pass only
    # walks listed members plus top folders; without these flags an
    # unlisted intermediate dir kept the archive's embedded uid/gid -
    # round 5420000, bilalcaliskan.zookeeper). GNU tar ignores
    # --owner/--group it cannot apply (non-root: rc=0), so passing
    # them whenever named is safe; the post pass still surfaces a
    # real chown failure.
    private def tar_argv(op : String, src : String, dest : String, exclude : Array(String), include_files : Array(String), keep_newer : Bool, extra_opts : Array(String)) : Array(String)?
      tar = tar_bin || return nil
      argv = [tar, op, "-C", command_dest(dest)]
      if zipflag = tar_zipflag(src)
        argv << zipflag
      end
      unless extra_opts.empty?
        argv << "--show-transformed-names"
        extra_opts.each { |opt| argv << opt }
      end
      if owner = @params["owner"]?
        argv << "--owner=#{owner}"
      end
      if group = @params["group"]?
        argv << "--group=#{group}"
      end
      argv << "--keep-newer-files" if keep_newer
      exclude.each { |pattern| argv << "--exclude=#{pattern.rstrip('/')}" }
      argv << "-f" << src
      argv.concat(include_files)
      argv
    end

    private def tar_shell(argv : Array(String)) : String
      argv.map { |arg| shell_single_quote(arg) }.join(" ")
    end

    # A meaningful-difference line from `tar --compare` - matches
    # Ansible's TgzArchive#is_unarchived regex set, NOT a raw exit
    # code: GNU tar exits nonzero for output real must NOT treat as
    # changed, most notably the benign "Cannot stat" warning
    # --strip-components itself emits for the stripped top-level path.
    UID_DIFF_PATTERN                = /: Uid differs$/
    GID_DIFF_PATTERN                = /: Gid differs$/
    MODE_DIFF_PATTERN               = /: Mode differs$/
    ALWAYS_MEANINGFUL_DIFF_PATTERNS = [
      /: Mod time differs$/, /: Invalid owner/, /: Invalid group/, /: Symlink differs$/,
      /: Contents differ$/, /: Size differs$/,
    ]
    EMPTY_FILE_WARNING   = /: : Warning: Cannot stat: No such file or directory$/
    MISSING_FILE_WARNING = /: Warning: Cannot stat: No such file or directory$/

    private def tar_changed?(src : String, dest : String, exclude : Array(String), include_files : Array(String), keep_newer : Bool, extra_opts : Array(String) = [] of String) : Bool
      argv = tar_argv("--diff", src, dest, exclude, include_files, keep_newer, extra_opts) || return true
      result = remote_exec(tar_shell(argv))
      lines = (result[:stdout].split("\n") + result[:stderr].split("\n"))

      # TgzArchive#is_unarchived only treats a Uid/Gid/Mode-differs
      # line as a change when the matching owner:/group:/mode: param
      # was NOT given (the attribute pass is trusted to apply it;
      # re-flagging would make the task permanently non-idempotent),
      # and Uid/Gid lines count at all only when running as root -
      # a non-root extraction can never set arbitrary ownership, so
      # a mismatch against the archive's embedded owner is neither
      # a real change nor fixable (round 134 alertmanager for the
      # mode half, round 60152 juju4.polarproxy for uid/gid).
      owner_set = !@params["owner"]?.nil?
      group_set = !@params["group"]?.nil?
      mode_set = !@params["mode"]?.nil?
      running_as_root = LibC.getuid == 0

      exempt_from_diff = {
        UID_DIFF_PATTERN  => !running_as_root || owner_set,
        GID_DIFF_PATTERN  => !running_as_root || group_set,
        MODE_DIFF_PATTERN => mode_set,
      }

      lines.any? { |line| meaningful_diff_line?(line, exempt_from_diff) }
    end

    private def meaningful_diff_line?(line : String, exempt_from_diff : Hash(Regex, Bool)) : Bool
      return false if EMPTY_FILE_WARNING.matches?(line)
      return true if ALWAYS_MEANINGFUL_DIFF_PATTERNS.any?(&.matches?(line)) || MISSING_FILE_WARNING.matches?(line)

      exempt_from_diff.any? { |pattern, exempt| !exempt && pattern.matches?(line) }
    end

    private def extract_tar(src : String, dest : String, exclude : Array(String), include_files : Array(String), keep_newer : Bool, extra_opts : Array(String) = [] of String) : NamedTuple(cmd: Array(String), exit_code: Int32, stdout: String, stderr: String)
      argv = tar_argv("--extract", src, dest, exclude, include_files, keep_newer, extra_opts) ||
             return {cmd: [] of String, exit_code: 127, stdout: "", stderr: "Unable to find required 'gtar' or 'tar' binary in the path"}
      result = remote_exec(tar_shell(argv))
      {cmd: argv, exit_code: result[:exit_code], stdout: result[:stdout], stderr: result[:stderr]}
    end

    @zip_effective_excludes : Array(String)? = nil
    @zipinfo_prefix : {String, String}? = nil

    private record ZipInspection, changed : Bool, diff : String, excludes : Array(String), failure : PluginResult?
    private record ZipMember, path : String, dest_path : String, perms : String, ztype : Char, ftype : Char, size : Int64, timestamp : Int64
    private record ZipOwnership, run_uid : Int64, run_gid : Int64, run_owner : String, run_group : String, desired_uid : Int64, desired_gid : Int64, desired_owner : String, desired_group : String, groups : Array(Int64)
    private record ZipMemberOutcome, changed : Bool, line : String?, failure : PluginResult?
    private alias ZipStat = NamedTuple(size: Int64, uid: Int64, gid: Int64, mode: Int32, mtime: Int64, kind: Char)

    private def zip_effective_excludes : Array(String)
      @zip_effective_excludes || parse_list_param(@params["exclude"]?)
    end

    private def zipinfo_prefix : {String, String}
      if cached = @zipinfo_prefix
        return cached
      end
      @zipinfo_prefix = if path = find_bin_path("zipinfo")
                          {path, ""}
                        else
                          {unzip_bin, "-Zl"}
                        end
    end

    # unarchive.py's ZipArchive#is_unarchived, including its itemized
    # "--diff"-style `diff` string and its keep_newer excludes mutation.
    private def inspect_zip(src : String, dest : String, exclude : Array(String), include_files : Array(String), keep_newer : Bool) : ZipInspection
      excludes = exclude.dup
      listing = zip_inspection_listing(src, exclude, include_files)
      changed = listing[:exit_code] != 0
      diff = String::Builder.new
      ownership = zip_ownership_context
      members = zip_listing_members(listing[:stdout], dest)
      dest_paths = members.map(&.dest_path)
      dest_paths.uniq!
      stats = zip_member_stats(dest_paths)
      content_members = zip_content_candidates(members, stats, excludes)
      member_paths = content_members.map(&.path)
      member_paths.uniq!
      content_dest_paths = content_members.map(&.dest_path)
      content_dest_paths.uniq!
      archive_hashes = zip_archive_checksums(src, member_paths)
      dest_hashes = zip_dest_checksums(content_dest_paths)
      members.each do |member|
        next if excludes.includes?(member.path)
        stat = stats[member.dest_path]?
        outcome = zip_inspect_member(member, stat, archive_hashes[member.path]?, dest_hashes[member.dest_path]?, excludes, keep_newer, ownership)
        if failure = outcome.failure
          return ZipInspection.new(changed: true, diff: "", excludes: excludes, failure: failure)
        end
        changed = true if outcome.changed
        if line = outcome.line
          diff << line << '\n'
        end
      end
      ZipInspection.new(changed: changed, diff: diff.to_s, excludes: excludes, failure: nil)
    end

    private def zip_inspection_listing(src : String, exclude : Array(String), include_files : Array(String)) : NamedTuple(exit_code: Int32, stdout: String, stderr: String)
      bin, flag = zipinfo_prefix
      argv = [bin]
      argv << flag unless flag.empty?
      argv << "-T" << "-s" << src
      unless exclude.empty?
        argv << "-x"
        argv.concat(exclude)
      end
      argv.concat(include_files) unless include_files.empty?
      remote_exec(argv.map { |part| shell_single_quote(part) }.join(" "))
    end

    private def zip_listing_members(stdout : String, dest : String) : Array(ZipMember)
      members = [] of ZipMember
      stdout.each_line do |line|
        if member = zip_listing_member(line, dest)
          members << member
        end
      end
      members
    end

    private def zip_listing_member(line : String, dest : String) : ZipMember?
      pcs = line.lstrip.split(/\s+/, 8)
      return nil unless pcs.size == 8
      perms = pcs[0]
      return nil unless perms.size.in?(7, 8, 10)
      return nil unless "dl-?".includes?(perms[0]) && perms[1..].chars.all? { |perm_char| "rwxstah-".includes?(perm_char) }
      return nil unless pcs[6].size == 15
      path = pcs[7]
      ftype = zip_member_ftype(path, perms[0]) || return nil
      dest_path = contained_member_path(dest, path) || return nil
      ZipMember.new(
        path: path,
        dest_path: dest_path,
        perms: perms,
        ztype: perms[0],
        ftype: ftype,
        size: pcs[3].to_i64,
        timestamp: ansible_zip_epoch(pcs[6])
      )
    end

    private def zip_member_ftype(path : String, ztype : Char) : Char?
      return 'd' if path.ends_with?('/')
      return 'L' if ztype == 'l'
      return 'f' if ztype == '-' || ztype == '?'
      nil
    end

    private def zip_content_candidates(members : Array(ZipMember), stats : Hash(String, ZipStat), excludes : Array(String)) : Array(ZipMember)
      members.select do |member|
        next false if member.ftype != 'f' || excludes.includes?(member.path)
        stat = stats[member.dest_path]?
        !stat.nil? && stat[:kind] == 'f'
      end
    end

    private def zip_ownership_context : ZipOwnership
      run_uid = LibC.getuid.to_i64
      run_gid = LibC.getgid.to_i64
      run_owner = zip_username_for_uid(run_uid)
      run_group = zip_groupname_for_gid(run_gid)
      desired_uid, desired_gid = zip_desired_ownership
      desired_owner = zip_username_for_uid(desired_uid)
      desired_group = zip_groupname_for_gid(desired_gid)
      groups = zip_run_groups
      ZipOwnership.new(
        run_uid: run_uid,
        run_gid: run_gid,
        run_owner: run_owner,
        run_group: run_group,
        desired_uid: desired_uid,
        desired_gid: desired_gid,
        desired_owner: desired_owner,
        desired_group: desired_group,
        groups: groups
      )
    end

    private def zip_inspect_member(member : ZipMember, stat : ZipStat?, archive_hash : String?, dest_hash : String?, excludes : Array(String), keep_newer : Bool, ownership : ZipOwnership) : ZipMemberOutcome
      unless stat
        return ZipMemberOutcome.new(true, ">#{member.ftype}++++++.?? #{member.path}", nil)
      end
      if zip_kind_mismatch?(member.ftype, stat[:kind])
        return ZipMemberOutcome.new(true, "c#{member.ftype}++++++.?? #{member.path}", nil)
      end
      itemized = ".#{member.ftype}.......??".chars
      change = false
      if stat[:kind] == 'f'
        file_result = zip_compare_mtime_and_size(member, stat, keep_newer, excludes, itemized)
        return ZipMemberOutcome.new(false, nil, nil) if file_result[:skip]
        change = file_result[:changed]
        if archive_hash != dest_hash
          change = true
          itemized[2] = 'c'
        end
      end
      mode_result = zip_apply_mode_change(member, stat, itemized)
      return ZipMemberOutcome.new(true, nil, mode_result[:failure]) if mode_result[:failure]
      change = true if mode_result[:changed]
      if ownership_failure = zip_apply_ownership_change(member, stat, ownership, itemized)
        return ZipMemberOutcome.new(true, nil, ownership_failure)
      end
      change = true if itemized[6] != '.'
      return ZipMemberOutcome.new(false, nil, nil) unless change
      ZipMemberOutcome.new(true, itemized.join + " " + member.path, nil)
    end

    private def zip_kind_mismatch?(ftype : Char, kind : Char) : Bool
      kind != (ftype == 'L' ? 'l' : ftype)
    end

    private def zip_compare_mtime_and_size(member : ZipMember, stat : ZipStat, keep_newer : Bool, excludes : Array(String), itemized : Array(Char)) : NamedTuple(changed: Bool, skip: Bool)
      change = false
      if keep_newer
        if member.timestamp > stat[:mtime]
          change = true
          itemized[4] = 't'
        elsif member.timestamp < stat[:mtime]
          excludes << member.path
          return {changed: false, skip: true}
        end
      elsif member.timestamp != stat[:mtime]
        change = true
        itemized[4] = 't'
      end
      if member.size != stat[:size]
        change = true
        itemized[3] = 's'
      end
      {changed: change, skip: false}
    end

    private def zip_apply_mode_change(member : ZipMember, stat : ZipStat, itemized : Array(Char)) : NamedTuple(changed: Bool, failure: PluginResult?)
      return {changed: false, failure: nil} if member.ftype == 'L'
      target_mode = zip_inspect_target_mode(member.perms, member.ztype, member.path, stat[:mode])
      if target_mode.is_a?(PluginResult)
        return {changed: false, failure: target_mode}
      end
      changed = target_mode != stat[:mode]
      itemized[5] = 'p' if changed
      {changed: changed, failure: nil}
    end

    private def zip_apply_ownership_change(member : ZipMember, stat : ZipStat, ownership : ZipOwnership, itemized : Array(Char)) : PluginResult?
      if failure = zip_ownership_failure(member, ownership)
        return failure
      end
      itemized[6] = 'o' if stat[:uid] != ownership.desired_uid
      itemized[6] = 'g' if stat[:gid] != ownership.desired_gid
      nil
    end

    private def zip_ownership_failure(member : ZipMember, ownership : ZipOwnership) : PluginResult?
      if ownership.run_uid != 0 && (ownership.desired_owner != ownership.run_owner || ownership.desired_uid != ownership.run_uid)
        return PluginResult.module_crash("Cannot change ownership of #{member.path} to #{ownership.desired_owner}, as user #{ownership.run_owner}")
      end
      if ownership.run_uid != 0 && (ownership.desired_group != ownership.run_group || ownership.desired_gid != ownership.run_gid) && !ownership.groups.includes?(ownership.desired_gid)
        return PluginResult.module_crash("Cannot change group ownership of #{member.path} to #{ownership.desired_group}, as user #{ownership.run_owner}")
      end
      nil
    end

    private def zip_inspect_target_mode(perms : String, ztype : Char, path : String, current : Int32) : Int32 | PluginResult
      if mode = @params["mode"]?.presence
        if numeric = PluginHelpers::FileAttrs.parse_mode(mode)
          return numeric
        end
        begin
          return resolve_symbolic_mode(current, mode)
        rescue InvalidModeError | ArgumentError
          clause = invalid_symbolic_clause(mode) || mode
          failure = PluginResult.new(changed: false, failed: true, msg: "bad symbolic permission for mode: #{clause}", path: path)
          failure.key_order = ["changed", "failed", "exception", "msg", "path"]
          return failure
        end
      end
      permstr = perms[1..]
      umask = 0
      if permstr.size == 6
        permstr = (path.ends_with?('/') || permstr == "rwx---") ? "rwxrwxrwx" : "rw-rw-rw-"
        umask = system_umask
      elsif permstr.size == 7
        permstr = permstr == "rwxa---" ? "rwxrwxrwx" : "rw-rw-rw-"
        umask = system_umask
      end
      ztype == '?' ? permstr_bits(permstr, 0) : permstr_bits(permstr, umask)
    end

    private def permstr_bits(permstr : String, umask : Int32) : Int32
      revstr = permstr.reverse
      mode = 0
      3.times do |j|
        3.times do |i|
          index = i + 3 * j
          if index < revstr.size && "rwxst".includes?(revstr[index])
            mode |= 1 << index
          end
        end
      end
      mode & ~umask
    end

    private def invalid_symbolic_clause(mode : String) : String?
      mode.split(',').each do |clause|
        # Keep the empty leading section of a clause like "+x", ansible's
        # implicit all-users scope.
        sections = clause.split(/[+=-]/)
        users = sections.shift? || ""
        users = "ugo" if users.empty? || users == "a"
        return clause unless users.matches?(/\A[ugo]+\z/)
        sections.each { |perms| return clause unless perms.matches?(/\A[rwxXstugo]*\z/) }
      end
      nil
    end

    private def zip_member_stats(paths : Array(String)) : Hash(String, ZipStat)
      stats = {} of String => ZipStat
      paths.each_slice(MEMBER_CHUNK_SIZE) do |chunk|
        quoted = chunk.map { |path| shell_single_quote(path) }.join(" ")
        output = remote_exec("stat -c '%s|%u|%g|%a|%Y|%f|%n' -- #{quoted} 2>/dev/null")
        output[:stdout].each_line do |line|
          pcs = line.split('|')
          next unless pcs.size >= 7
          raw_mode = pcs[5].to_i?(16) || 0
          path = pcs[6..].join('|')
          stats[path] = {
            size:  pcs[0].to_i64,
            uid:   pcs[1].to_i64,
            gid:   pcs[2].to_i64,
            mode:  pcs[3].to_i(8),
            mtime: pcs[4].to_i64,
            kind:  zip_stat_kind(raw_mode),
          }
        end
      end
      stats
    end

    private def zip_stat_kind(raw_mode : Int32) : Char
      case raw_mode & 0xF000
      when 0x4000 then 'd'
      when 0x8000 then 'f'
      when 0xA000 then 'l'
      else             'o'
      end
    end

    private def zip_username_for_uid(uid : Int64) : String
      if user = System::User.find_by?(id: uid.to_s)
        return user.username
      end
      name = remote_exec("getent passwd #{uid} 2>/dev/null")[:stdout].split(':').first?
      name && !name.empty? ? name : uid.to_s
    end

    private def zip_groupname_for_gid(gid : Int64) : String
      if grp = System::Group.find_by?(id: gid.to_s)
        return grp.name
      end
      name = remote_exec("getent group #{gid} 2>/dev/null")[:stdout].split(':').first?
      name && !name.empty? ? name : gid.to_s
    end

    private def zip_run_groups : Array(Int64)
      remote_exec("id -G 2>/dev/null")[:stdout].split.compact_map { |value| value.to_i64? }
    end

    private def zip_archive_checksums(src : String, members : Array(String)) : Hash(String, String)
      checksums = {} of String => String
      members.each_slice(MEMBER_CHUNK_SIZE) do |chunk|
        parts = ["src=#{shell_single_quote(src)}"]
        chunk.each_with_index do |member, index|
          parts << "printf '#{index}|'"
          parts << "unzip -p \"$src\" #{shell_single_quote(member)} 2>/dev/null | md5sum"
          parts << "printf '\\n'"
        end
        remote_exec(parts.join("; "))[:stdout].each_line do |line|
          pcs = line.split('|')
          next unless pcs.size >= 2
          next unless index = pcs[0].to_i?
          next unless index < chunk.size
          if checksum = pcs[1].split(" ").first?
            checksums[chunk[index]] = checksum unless checksum.empty?
          end
        end
      end
      checksums
    end

    private def zip_dest_checksums(paths : Array(String)) : Hash(String, String)
      checksums = {} of String => String
      paths.each_slice(MEMBER_CHUNK_SIZE) do |chunk|
        quoted = chunk.map { |path| shell_single_quote(path) }.join(" ")
        output = remote_exec("md5sum -z -- #{quoted} 2>/dev/null")
        output[:stdout].split('\0').each do |record|
          next unless record.size >= 35
          next unless record[32, 2] == "  "
          checksums[record[34..]] = record[0, 32]
        end
      end
      checksums
    end

    # The ownership real compares every member against: the task's own
    # owner:/group: when given, else the user/group the module itself
    # runs as. A name that cannot be looked up falls back to that same
    # run user, exactly as unarchive.py's pwd.getpwnam/grp.getgrnam
    # except-path does.
    private def zip_desired_ownership : {Int64, Int64}
      uid = LibC.getuid.to_i64
      gid = LibC.getgid.to_i64

      if owner = @params["owner"]?.presence
        begin
          uid = resolve_owner_uid(owner).to_i64
        rescue OwnerLookupFailure
        end
      end

      if group = @params["group"]?.presence
        begin
          gid = resolve_group_gid(group).to_i64
        rescue OwnerLookupFailure
        end
      end

      {uid, gid}
    end

    # `umask` is a shell builtin, so ask the shell the plugin itself runs
    # through - never LibC.umask, which would mutate this process.
    private def system_umask : Int32
      @system_umask ||= remote_exec("umask")[:stdout].strip.to_i(8)
    end

    # Ansible's ZipArchive#_valid_time_stamp: regex-parse
    # "YYYYMMDD.HHMMSS", clamp pre-1980 to 1980-01-01 and post-2107
    # to 2107-12-31 23:59:59, then time.mktime with tm_isdst=-1 so
    # libc resolves the DST-less wall clock with the host's DST
    # rules (issue #2367). (The 2038 clamp never fires on 64-bit
    # time_t.)
    private def ansible_zip_epoch(timestamp : String) : Int64
      match = timestamp.match(/^(\d{4})(\d{2})(\d{2})\.(\d{2})(\d{2})(\d{2})$/)
      unless match
        return ansible_mktime(1980, 1, 1, 0, 0, 0)
      end

      year = match[1].to_i
      month = match[2].to_i
      day = match[3].to_i
      hour = match[4].to_i
      minute = match[5].to_i
      second = match[6].to_i

      # Python's time.mktime rejects out-of-range fields (month 13, hour
      # 24, ...) with ValueError, which ansible's try/except folds back
      # to the 1980 epoch; glibc's mktime would instead normalize them,
      # so the range has to be checked before the C call.
      if !(1..12).includes?(month) || !(1..31).includes?(day) ||
         hour > 23 || minute > 59 || second > 61
        return ansible_mktime(1980, 1, 1, 0, 0, 0)
      end

      if year < 1980
        ansible_mktime(1980, 1, 1, 0, 0, 0)
      elsif year > 2107
        ansible_mktime(2107, 12, 31, 23, 59, 59)
      else
        ansible_mktime(year, month, day, hour, minute, second)
      end
    end

    # time.mktime's equivalent: local-TZ conversion with
    # tm_isdst=-1 (see #ansible_zip_epoch). Runs in this process's
    # local TZ - identical to the module's for
    # ansible_connection=local.
    private def ansible_mktime(year : Int32, month : Int32, day : Int32, hour : Int32, minute : Int32, second : Int32) : Int64
      tm = LibC::Tm.new
      tm.tm_year = year - 1900
      tm.tm_mon = month - 1
      tm.tm_mday = day
      tm.tm_hour = hour
      tm.tm_min = minute
      tm.tm_sec = second
      tm.tm_isdst = -1
      LibC.mktime(pointerof(tm))
    end

    # Real's ZipArchive resolves `unzip` through get_bin_path and runs it
    # with that ABSOLUTE path as argv[0], so every reported
    # extract_results.cmd carries "/usr/bin/unzip" and never a bare
    # "unzip" - the same shape tar_bin reproduces for the tar handlers.
    @unzip_bin_cache : String?

    private def unzip_bin : String
      @unzip_bin_cache ||= find_bin_path("unzip") || "unzip"
    end

    private def extract_zip(src : String, dest : String, exclude : Array(String), include_files : Array(String), _keep_newer : Bool, extra_opts : Array(String) = [] of String) : NamedTuple(cmd: Array(String), exit_code: Int32, stdout: String, stderr: String)
      # No -q: Ansible invokes plain `unzip -o src -d dest`, and
      # Info-ZIP unzip exits 1 (warning) when it sanitizes a member;
      # -q suppresses both, letting a zip-slip-shaped archive
      # "succeed" here while Ansible fails outright. The argv is
      # real's own order (binary, -o, extra_opts, archive, -x list,
      # include operands, -d <b_dest>) - extra_opts right after -o,
      # so `-j` junks paths to basenames. Reported verbatim as
      # extract_results.cmd.
      argv = [unzip_bin, "-o"]
      argv.concat(extra_opts)
      argv << src
      unless exclude.empty?
        argv << "-x"
        argv.concat(exclude)
      end
      argv.concat(include_files)
      argv << "-d"
      argv << command_dest(dest)
      result = remote_exec(argv.map { |part| shell_single_quote(part) }.join(" "))
      {cmd: argv, exit_code: result[:exit_code], stdout: result[:stdout], stderr: result[:stderr]}
    end

    # owner:/group:/mode: apply to every EXTRACTED path
    # (dest/<member> per archive member, ansible#35426) on every
    # run - including an already-extracted rerun - and never to dest
    # as a directory target (a member resolving onto dest itself is
    # ordinary; see apply_dest_attributes). A blanket `find dest`
    # (the old shape) also reached pre-existing unrelated files
    # under dest, which Ansible never touches (buluma.daemonize: a
    # sibling get_url tarball in dest got chmod'd). So attributes
    # apply to each member's own path explicitly: `find` takes every
    # member path as a start argument (plus `-maxdepth 0`), batched
    # with `-exec ... +` and chunked at MEMBER_CHUNK_SIZE so a huge
    # member count cannot blow past one command line's length limit.
    MEMBER_CHUNK_SIZE = 200

    # GNU tar's own long option, and the name every accepted spelling
    # of it prefixes.
    STRIP_COMPONENTS_OPTION = "--strip-components"

    # Whether an extra_opts element names tar's strip option.
    # Besides `--strip-components`, tar accepts `--strip` and any
    # unambiguous abbreviation (`--strip-c=1`, `--stri=1`), in
    # `=`-joined or separate-value form. Real tar applies the strip
    # while LISTING too (extra_opts via --show-transformed-names),
    # so the attribute pass sees flattened paths (issue #2297).
    private def strip_option?(opt : String) : Bool
      name = opt.split("=", 2)[0]
      return false unless name.starts_with?("--strip")
      STRIP_COMPONENTS_OPTION.starts_with?(name)
    end

    # The strip count requested through extra_opts, if any (the
    # `--strip=N`-style joined form or the option and its value as
    # separate elements - tar accepts both). Zips never see extra_opts
    # (they aren't forwarded to `unzip`), so the count only ever applies
    # to the tar handler's own on-disk layout.
    private def strip_components_count : Int32
      opts = parse_list_param(@params["extra_opts"]?)
      opts.each_with_index do |opt, index|
        next unless strip_option?(opt)
        joined_value = opt.split("=", 2)[1]?
        return joined_value.to_i if joined_value
        return opts[index + 1]?.try(&.to_i?) || 0
      end
      0
    end

    # extra_opts entries that AREN'T a tar flag (don't start with "-")
    # are positional MEMBER NAMES to tar - `tar --extract -f a.tar
    # hugo` extracts only that member (darkwizard242.hugo). The
    # attribute pass's member list must respect the same filter or
    # it walks members never extracted. The split flag-value form
    # (`--strip-components 1`) is not a member name either: its
    # value ("1") matched no member and silently emptied the whole
    # attribute pass (round 1300009). Empty when every entry is a
    # flag, meaning "no member filter".
    private def extra_opts_member_filter : Array(String)
      opts = parse_list_param(@params["extra_opts"]?)
      member_names = [] of String
      value_next = false
      opts.each do |opt|
        if value_next
          value_next = false
        elsif opt.starts_with?("-")
          value_next = strip_option?(opt) && !opt.includes?("=")
        else
          member_names << opt
        end
      end
      member_names
    end

    # Whether a member survives the extra_opts positional operands:
    # exact match (or a named directory's contents) by default, GLOB
    # patterns once --wildcards is given (igor_nikiforov.etcd's
    # `--wildcards` + "*/etcd" shape, issue #2001).
    private def extra_opts_member_filter_matches?(member : String, member_filter : Array(String)) : Bool
      return true if member_filter.empty?
      return member_matches_any_pattern?(member_filter, member) if extra_opts_wildcards?
      member_filter.any? { |named| member == named || member.starts_with?("#{named}/") }
    end

    # tar's default is exact member matching; --wildcards switches the
    # operands to glob patterns and --no-wildcards switches them back, last
    # flag winning.
    private def extra_opts_wildcards? : Bool
      wildcards = false
      parse_list_param(@params["extra_opts"]?).each do |opt|
        wildcards = true if opt == "--wildcards"
        wildcards = false if opt == "--no-wildcards"
      end
      wildcards
    end

    # Whether an archive member survives the include:/exclude: filter.
    # tar's member args glob-match the member itself AND pull in the
    # whole tree under a matched directory (GNU tar lists/extracts a
    # named directory with its contents), so a prefix match counts;
    # zip's filtering is pure fnmatch per member (unarchive.py's
    # files_in_archive walk), so the prefix rule only applies to the
    # tar handler. Unbracketed fnmatch specials (* ?) are translated,
    # everything else is literal.
    private def member_matches_any_pattern?(patterns : Array(String), member : String, tree = true) : Bool
      patterns.any? do |pattern|
        return true if member == pattern
        return true if tree && member.starts_with?("#{pattern}/")
        begin
          escaped = pattern.gsub(/[\\^$.|+(){}]/) { |special| "\\#{special}" }
            .gsub("*", ".*")
            .gsub("?", ".")
            .gsub("[", "\\[").gsub("]", "\\]")
          Regex.new("^#{escaped}$").matches?(member)
        rescue ArgumentError
          # An uncompilable pattern (invalid UTF-8 in a member name or
          # pattern) matches nothing, as it did under the bare rescue.
          false
        end
      end
    end

    # tar's --exclude is UNANCHORED: it matches the member itself,
    # anything under a matching directory, and any component-
    # boundary suffix (`exclude: [LICENSE]` excludes
    # `wrapper/LICENSE`). Mirrored here for the tar handler's
    # attribute walk, whose list comes from a plain `tar tf` rather
    # than tar's own --exclude-filtered listing (round 5460257).
    private def member_matches_unanchored_exclude?(pattern : String, member : String) : Bool
      components = member.split("/")
      components.each_index do |index|
        suffix = components[index..].reject(&.empty?).join("/")
        next if suffix.empty?
        return true if member_matches_any_pattern?([pattern], suffix)
      end
      false
    end

    # Maps an archive-listing member path to its on-disk path under dest
    # after --strip-components=N stripping (mirroring GNU tar's own
    # semantics: N leading path components removed, a member left with
    # nothing is not extracted at all). Nil when the member vanishes.
    private def stripped_member(member : String, strip : Int32) : String?
      return member if strip.zero?
      components = member.split("/")
      stripped = components[strip..]?
      return nil if stripped.nil? || stripped.all?(&.empty?)
      stripped.reject(&.empty?).join("/")
    end

    # The on-disk path a member maps to under dest, or nil when it
    # must NOT be touched. Member names are attacker-controlled:
    # - a leading '/' is stripped exactly as GNU tar (--no-absolute-
    #   names), unzip and Ansible's files_in_archive treat it;
    # - a member whose normalized path is not dest or under dest is
    #   dropped outright (tar refuses such members at extraction and
    #   unzip strips them, but the LISTING still carries the raw
    #   name - feeding it to find/chown/chmod let an archive direct
    #   attribute changes at arbitrary paths outside dest). The
    #   check is lexical (Path#normalize), matching the extraction
    #   tools' own sanitize; dest reached through a symlinked parent
    #   is out of scope the same way.
    # dest itself is a legitimate result (the "./" member of a
    # `tar czf x.tar.gz .` archive - see apply_dest_attributes).
    private def contained_member_path(dest : String, member : String) : String?
      cleaned = member.lstrip('/')
      return nil if cleaned.empty?
      dest_norm = Path[dest].normalize.to_s
      path = Path[dest, cleaned].normalize.to_s
      return nil unless path == dest_norm || dest_norm == "/" || path.starts_with?("#{dest_norm}/")
      path
    end

    # The filtered, --strip-components-transformed member names
    # real's attribute pass walks (files_in_archive: the listing
    # after extra_opts transforms, the include:/exclude: filters).
    # A member collapsing onto dest itself under stripping comes
    # back as "" - tar extracts nothing there, but Ansible's
    # join(dest, "") puts dest itself on the attribute list, so the
    # per-member pass maps "" onto dest (live-verified: mode
    # "0750" over --strip-components=1 ends with dest itself at
    # 0750, like every extracted member).
    private def attribute_member_names(handler : Symbol, src : String) : Array(String) # ameba:disable Metrics/CyclomaticComplexity
      include_files = parse_list_param(@params["include"]?)
      if handler == :zip
        excludes = zip_effective_excludes
        return members(:zip, src).flat_map do |member|
          if !include_files.empty?
            include_files.select { |pattern| member_matches_any_pattern?([pattern], member, false) }.map { member }
          elsif excludes.any? { |pattern| member_matches_any_pattern?([pattern], member, false) }
            [] of String
          else
            [member]
          end
        end
      end
      strip = handler == :tar ? strip_components_count : 0
      member_filter = handler == :tar ? extra_opts_member_filter : [] of String
      exclude_files = parse_list_param(@params["exclude"]?).map(&.rstrip('/'))
      members(handler, src).compact_map do |raw_member|
        member = raw_member
        if handler == :tar && member.starts_with?('/')
          member = member.size > 1 ? member[1..] : ""
        end
        next nil if handler == :tar && !extra_opts_member_filter_matches?(member, member_filter)
        # include:/exclude: filter the EXTRACTION and real's
        # attribute walk carries the same filter; without it this
        # pass walks members never extracted, failing every find
        # (round 2100210). exclude: entries lose a trailing '/'
        # like real's excludes prep.
        next nil if !include_files.empty? && !member_matches_any_pattern?(include_files, member, handler == :tar)
        # exclude: on tar mirrors tar's UNANCHORED --exclude (see
        # member_matches_unanchored_exclude?); this list comes from
        # a plain `tar tf`, so anchored matching let excluded,
        # stripped members survive and fail every find (round
        # 5460257). Zip keeps the anchored per-name match, like
        # unzip's -x and real's ZipArchive fnmatch.
        if handler == :tar
          next nil if exclude_files.any? { |pattern| member_matches_unanchored_exclude?(pattern, member) }
        else
          next nil if exclude_files.any? { |pattern| member_matches_any_pattern?([pattern], member) }
        end
        stripped_member(member, strip) || ""
      end
    end

    # One path real's attribute pass visits, with both spellings this
    # engine needs: `raw` is the on-disk path (find's start argument, and
    # what find echoes back for every start point it could stat), `quoted`
    # is that same path shell-quoted for the command line, and `real` is
    # the path real's own file_args carried - the one its OSError reports
    # (see exploded_member_path/exploded_top_folder_path).
    alias AttributePath = NamedTuple(raw: String, quoted: String, real: String)

    # Shell-quoted on-disk paths for every archive member, after
    # --strip-components stripping.
    private def stripped_member_paths(dest : String, handler : Symbol, src : String) : Array(AttributePath)
      attribute_member_names(handler, src).compact_map do |name|
        # Containment FIRST: a member like `../../etc` (or an absolute
        # one) normalizes outside dest and must never reach find/chown/
        # chmod as a start argument - see contained_member_path.
        raw = name.empty? ? dest : contained_member_path(dest, name)
        next nil if raw.nil?
        {raw: raw, quoted: shell_single_quote(raw), real: exploded_member_path(dest, name)}
      end
    end

    # Real's file_args['path'] for one archive member
    # (unarchive.py's main(): `os.path.join(b_dest, filename)`), where
    # b_dest is the ABSOLUTE dest and filename keeps its archive spelling -
    # a zip directory entry's trailing slash included. That spelling is
    # what the "Unexpected error when accessing exploded file." failure
    # quotes, so it must not go through the stripping/containment
    # normalization the find start argument does.
    private def exploded_member_path(dest : String, name : String) : String
      # posixpath.join returns the second argument unchanged when it is
      # absolute, which is why that arm comes first.
      return name if name.starts_with?("/")
      "#{command_dest(dest)}/#{name}"
    end

    # The extracted TOP-LEVEL folders real's attribute pass applies
    # owner:/group:/mode: to over and above the member list
    # (unarchive.py's top_folders, ansible#35426): for every
    # transformed member containing '/', its first path component
    # under dest. This gives archives listing only FILES (no dir
    # entries - apache-zookeeper-*.tar.gz) the top-dir ownership
    # real applies (round 5420000). Containment is still checked so
    # an escaped member cannot resurrect its first component here
    # either.
    private def top_folder_paths(dest : String, handler : Symbol, src : String) : Array(AttributePath)
      attribute_member_names(handler, src).compact_map do |name|
        next nil unless name.includes?("/")
        first_component = name.split("/").first? || ""
        next nil if first_component.empty?
        raw = contained_member_path(dest, first_component)
        next nil if raw.nil?
        # Real's top-folder loop joins onto the dest PARAM as given -
        # `"%s/%s" % (dest, f)` - so a relative dest keeps a relative
        # path here (double slash included), unlike the member arm.
        {raw: raw, quoted: shell_single_quote(raw), real: "#{dest}/#{first_component}"}
      end.uniq! { |path| path[:raw] }
    end

    # Real ORs each per-path attribute fixup into
    # res_args['changed'], so a member still differing from the
    # task's request flips the task to changed: true even on a
    # clean tar --diff - the warm rerun of a FAILED extraction
    # (issue #528), where --diff is clean because Uid/Gid lines are
    # exempted whenever the task gives owner:/group:, trusting THIS
    # pass, and real reports changed purely from the fixup, with no
    # re-extraction.
    private def apply_dest_attributes(dest : String, handler : Symbol, src : String) : NamedTuple(error: PluginResult?, changed: Bool, exploded: {String, Int32}?)
      return {error: nil, changed: false, exploded: nil} unless @params["owner"]? || @params["group"]? || @params["mode"]?

      # A tar built with `tar czf x.tar.gz -C src .` lists a "./"
      # member for the archived directory itself, which normalizes
      # right back to dest. Deliberately NOT filtered out: Ansible
      # applies a requested mode:/owner: to dest itself in this
      # shape (live-verified: dest at 700, archive "./" at 775, task
      # mode "0644" -> dest ends 644). Archives without a "./" member
      # simply never name dest. Member paths also go through
      # --strip-components stripping first (above), or verbatim
      # archive paths point at directories that don't exist on disk.
      member_paths = stripped_member_paths(dest, handler, src)
      # Real's own pass order: every LISTED member first, then the
      # top-level folders (unarchive.py's top_folders loop) - merged into
      # one chunked find walk here; the operations are idempotent, so a
      # top folder that is also an explicitly listed dir member is
      # simply visited twice, exactly like real does.
      paths = member_paths + top_folder_paths(dest, handler, src)
      paths = paths.uniq { |path| path[:raw] }
      return {error: nil, changed: false, exploded: nil} if paths.empty?

      if failure = identity_lookup_failure(paths)
        return {error: failure, changed: false, exploded: nil}
      end

      apply_attributes_on_chunks(paths, dest)
    end

    # One MEMBER_CHUNK_SIZE slice of the attribute pass at a time. Real
    # walks its member list in order, so the first attribute that fails
    # ends the whole pass, with `changed` carrying the fixups already
    # applied before it - the same way res_args is ORed member by member.
    private def apply_attributes_on_chunks(paths : Array(AttributePath), dest : String) : NamedTuple(error: PluginResult?, changed: Bool, exploded: {String, Int32}?)
      # find inherits the SSH login's working directory, usually /root (0700)
      # under a root login - a become_user such as prometheus cannot enter it
      # and find fails before touching any member ("Failed to change
      # directory: /root: Permission denied"). Ansible's own pass never has
      # this problem: set_owner/group/mode_if_different use os.lchown/chmod
      # on absolute paths, so it never depends on the process cwd at all.
      # A relative dest keeps the un-anchored form: it is meant to resolve
      # against the login cwd exactly as before.
      find_prefix = dest.starts_with?("/") ? "cd / && find" : "find"
      attrs_changed = false
      paths.each_slice(MEMBER_CHUNK_SIZE) do |chunk|
        # -P (GNU find's own default, made explicit here so a future
        # edit can't silently switch to -L): a symlink member start
        # argument must be examined AS a symlink, never followed -
        # -maxdepth 0 means find never descends past the start points
        # anyway, but -P also pins down the start-point lstat itself.
        member_args = "-P #{chunk.map(&.[:quoted]).join(" ")} -maxdepth 0"
        owner = apply_identity_on_chunk(member_args, find_prefix, dest, "owner", "chown", "! -user", chunk)
        attrs_changed ||= owner[:changed]
        return {error: owner[:error], changed: attrs_changed, exploded: owner[:exploded]} if owner[:error]
        return {error: nil, changed: attrs_changed, exploded: owner[:exploded]} if owner[:exploded]
        group = apply_identity_on_chunk(member_args, find_prefix, dest, "group", "chgrp", "! -group", chunk)
        attrs_changed ||= group[:changed]
        return {error: group[:error], changed: attrs_changed, exploded: group[:exploded]} if group[:error]
        return {error: nil, changed: attrs_changed, exploded: group[:exploded]} if group[:exploded]
        mode = apply_mode_on_chunk(member_args, find_prefix, dest, chunk)
        attrs_changed ||= mode[:changed]
        return {error: mode[:error], changed: attrs_changed, exploded: mode[:exploded]} if mode[:error]
        return {error: nil, changed: attrs_changed, exploded: mode[:exploded]} if mode[:exploded]
      end
      {error: nil, changed: attrs_changed, exploded: nil}
    end

    # basic.py resolves a requested owner/group NAME before
    # comparing and fails plainly on an unresolvable one ('chown
    # failed: failed to look up user <name>' - "user"/"group",
    # never "owner"). The walk is in listing order, so the reported
    # path is the FIRST member the pass reaches; that fail_json
    # never receives res_args (issue #2061). Each setter lstats its
    # member first, so a member not on disk cannot die here - the
    # batched pass reports it as "Unexpected error when accessing
    # exploded file." instead.
    private def identity_lookup_failure(paths : Array(AttributePath)) : PluginResult?
      path = paths.find { |entry| File.info?(entry[:real], follow_symlinks: false) }
      return nil unless path

      message = nil
      if owner = file_attr_param("owner")
        message = lookup_failure_message(owner) { resolve_owner_uid(owner) }
      end
      if message.nil? && (group = file_attr_param("group"))
        message = lookup_failure_message(group) { resolve_group_gid(group) }
      end
      return nil unless message

      failure = PluginResult.new(changed: false, failed: true, msg: message)
      failure.extra["path"] = JSON::Any.new(path[:real])
      add_path_info(failure, path[:real])
      # The registered result's key order, live-verified vs 2.21.6: the
      # controller's changed/exception around fail_json's failed/msg/path,
      # then add_path_info's stat block.
      failure.key_order = %w[changed failed exception msg path]
      failure
    end

    private def lookup_failure_message(name : String, &resolve : String -> Int64) : String?
      resolve.call(name)
      nil
    rescue ex : OwnerLookupFailure
      ex.message
    end

    # The member real's attribute pass would die on, when the
    # batched chown/chgrp/chmod died the same way: unarchive.py
    # walks files_in_archive in order and its os.lstat raises into
    # main()'s "Unexpected error when accessing exploded file." -
    # the FIRST member (archive order) that cannot be stat'ed. Each
    # tool here reports an unreachable path as "cannot access
    # '<path>': <strerror>" / "find: '<path>': <strerror>" (distinct
    # from "changing permissions of", which keeps the per-attribute
    # failure text), and the strerror maps back to basic.py's
    # errno. The lowest member index any such line names is real's
    # failing member; anything unparseable returns nil.
    # The lowest-index chunk entry a tool's stderr blames, with the
    # errno its message maps back to - the shared scan behind
    # exploded_from_stderr and identity_apply_failure, whose line
    # predicates differ but nothing else.
    private def stderr_blamed_entry(stderr : String, chunk : Array(AttributePath), &blame : String -> Bool) : {String, Errno}?
      index : Int32? = nil
      best : {String, Errno}? = nil
      stderr.each_line do |line|
        core = line.rpartition(": ")[0]
        next unless blame.call(core)
        entry_index = chunk.index do |entry|
          core.ends_with?("'#{entry[:raw]}'") || core.ends_with?("‘#{entry[:raw]}’")
        end
        next unless entry_index
        next if index && index <= entry_index
        text = line.rpartition(": ")[2]
        candidate = Errno.values.find { |candidate_errno| candidate_errno.message == text } || next
        index = entry_index
        best = {chunk[entry_index][:real], candidate}
      end
      best
    end

    private def exploded_from_stderr(stderr : String, chunk : Array(AttributePath)) : {String, Int32}?
      blamed = stderr_blamed_entry(stderr, chunk) { |core| core.includes?("cannot access") || core.starts_with?("find: ") }
      return nil unless blamed
      path, errno = blamed
      {path, errno.value}
    end

    # Real's fail_json("Unexpected error when accessing exploded file.",
    # exception=ex, **res_args): res_args is the completed extraction's
    # own result (handler/dest/src/extract_results plus the ORed changed
    # flag), and _return_formatted's add_path_info(dest) appends the
    # destination's uid/gid/owner/group/mode/state/size. `exception` stays
    # out of the dumped result (the callback strips it), it only feeds the
    # [ERROR] header's "<msg>: <exception>" chain.
    private def exploded_file_failure(dest : String, src : String, handler : Symbol, extract_results : JSON::Any?,
                                      changed : Bool, exploded : {String, Int32}) : PluginResult
      path, errno = exploded
      failure = PluginResult.new(
        changed: changed,
        failed: true,
        msg: "Unexpected error when accessing exploded file.",
        src: src,
        dest: dest,
        handler: handler_class_name(src, handler),
        exception: "[Errno #{errno}] #{Errno.new(errno).message}: b'#{path}'",
        # The same fail_json shape (and wire key order) the extraction
        # failure above reports: res_args' keys, msg, then
        # add_path_info's dest block.
        key_order: %w[changed dest extract_results gid group handler mode msg owner size src state uid]
      )
      failure.extra["extract_results"] = extract_results if extract_results
      # add_path_info probes the DEST PARAM as the task spelled it
      # (os.path.exists, then lstat) and adds nothing when that spelling
      # does not exist - even though the module itself resolved it with
      # os.path.abspath - so the stat block is conditional here, unlike
      # the success path's unconditional dest_stat_fields.
      add_path_info(failure, dest)
      failure
    end

    # chown and chgrp share Ansible's exact probe-then-apply shape
    # (set_owner_if_different / set_group_if_different): both are
    # identity changes with a -h no-dereference form, so one helper
    # drives both.
    private def apply_identity_on_chunk(member_args : String, find_prefix : String, dest : String, attribute : String,
                                        verb : String, probe_flag : String, chunk : Array(AttributePath)) : NamedTuple(error: PluginResult?, changed: Bool, exploded: {String, Int32}?)
      value = @params[attribute]? || return {error: nil, changed: false, exploded: nil}
      # -h: chown/chgrp must not dereference symlink members onto
      # their targets outside dest (Ansible uses os.lchown).
      #
      # The probe tests each path's lstat uid/gid first (the exact
      # set_owner/group_if_different comparison), so `changed`
      # flags only genuine differences and the apply is skipped
      # entirely on a conforming tree.
      probe = remote_exec("#{find_prefix} #{member_args} #{probe_flag} #{shell_single_quote(value)}")
      apply_cmd = "#{find_prefix} #{member_args} -exec #{verb} -h #{shell_single_quote(value)} {} +"
      # Apply when the probe found differing paths, and also when
      # the probe itself failed (e.g. an unresolvable name errors
      # find before any path is visited) - the blind apply's failure
      # then surfaces exactly as it always did.
      if probe[:exit_code] != 0 || !probe[:stdout].strip.empty?
        result = remote_exec(apply_cmd)
        if result[:exit_code] != 0
          if exploded = exploded_from_stderr(result[:stderr], chunk)
            return {error: nil, changed: true, exploded: exploded}
          end
          if failure = identity_apply_failure(attribute, result[:stderr], chunk)
            return {error: failure, changed: true, exploded: nil}
          end
          return {error: attribute_failure(dest, attribute, result), changed: true, exploded: nil}
        end
        {error: nil, changed: true, exploded: nil}
      else
        {error: nil, changed: false, exploded: nil}
      end
    end

    private def identity_apply_failure(attribute : String, stderr : String, chunk : Array(AttributePath)) : PluginResult?
      blamed = stderr_blamed_entry(stderr, chunk) { |core| core.includes?("changing ownership of") || core.includes?("changing group of") }
      return nil unless blamed
      path, errno = blamed
      failure = if attribute == "owner"
                  PluginResult.new(changed: false, failed: true, msg: "chown failed", path: path,
                    exception: "[Errno #{errno.value}] #{errno.message}: b'#{path}'")
                else
                  PluginResult.new(changed: false, failed: true, msg: "chgrp failed", path: path)
                end
      add_path_info(failure, path)
      failure.key_order = ["changed", "failed", "exception", "msg", "path"]
      failure
    end

    private def apply_mode_on_chunk(member_args : String, find_prefix : String, dest : String, chunk : Array(AttributePath)) : NamedTuple(error: PluginResult?, changed: Bool, exploded: {String, Int32}?)
      mode = @params["mode"]? || return {error: nil, changed: false, exploded: nil}
      unless mode.matches?(/\A[0-7]+\z/)
        if clause = invalid_symbolic_clause(mode)
          path = chunk.first? || return {error: nil, changed: false, exploded: nil}
          failure = PluginResult.new(changed: false, failed: true, msg: "mode must be in octal or symbolic form", path: path[:real])
          failure.extra["details"] = JSON::Any.new("bad symbolic permission for mode: #{clause}")
          add_path_info(failure, path[:real])
          failure.key_order = ["changed", "failed", "exception", "msg", "path"]
          return {error: failure, changed: false, exploded: nil}
        end
      end
      # ! -type l: chmod has no no-dereference form on Linux, so a
      # symlink member is SKIPPED entirely - chmodding through it
      # would change the target's mode anywhere on the filesystem.
      # Ansible chmods through then restores (net: unchanged), and
      # its re-lstat means a symlink can never flip `changed` - the
      # probe's ! -type l mirrors both.
      #
      # The ! -perm probe only runs for a pure-octal mode (the exact
      # set_mode_if_different comparison). A symbolic mode resolves
      # against EACH path's own current mode in real, which no
      # single find probe can express - those keep the blind apply
      # with no change detection.
      if mode.matches?(/\A[0-7]+\z/)
        probe = remote_exec("#{find_prefix} #{member_args} ! -type l ! -perm #{shell_single_quote(mode)}")
        apply_cmd = "#{find_prefix} #{member_args} ! -type l -exec chmod #{shell_single_quote(mode)} {} +"
        # Apply when the probe found differing paths, and also when
        # the probe itself failed - the blind apply's failure then
        # surfaces exactly as it always did.
        if probe[:exit_code] != 0 || !probe[:stdout].strip.empty?
          result = remote_exec(apply_cmd)
          if result[:exit_code] != 0
            if exploded = exploded_from_stderr(result[:stderr], chunk)
              return {error: nil, changed: true, exploded: exploded}
            end
            return {error: attribute_failure(dest, "mode", result), changed: true, exploded: nil}
          end
          {error: nil, changed: true, exploded: nil}
        else
          {error: nil, changed: false, exploded: nil}
        end
      else
        result = remote_exec("#{find_prefix} #{member_args} ! -type l -exec chmod #{shell_single_quote(mode)} {} +")
        if result[:exit_code] != 0
          if exploded = exploded_from_stderr(result[:stderr], chunk)
            return {error: nil, changed: false, exploded: exploded}
          end
          return {error: attribute_failure(dest, "mode", result), changed: false, exploded: nil}
        end
        {error: nil, changed: false, exploded: nil}
      end
    end

    private def attribute_failure(dest : String, attribute : String, result : NamedTuple(exit_code: Int32, stdout: String, stderr: String)) : PluginResult
      PluginResult.new(changed: true, failed: true, msg: "Failed to set #{attribute} under #{dest}: #{result[:stderr]}")
    end

    # Real's add_path_info lstat()s the dest PARAM, so a dest: that is a
    # symlink to the unpack directory reports the LINK's own mode/size and
    # state "link", never the directory it resolves to (issue #2314). `stat -c`
    # without -L lstats, and %f's file-type bits give the state without a
    # localized %F.
    private def dest_state(raw_mode : String?) : String
      case raw_mode.try(&.to_i?(16)).try(&.&(0xF000))
      when 0xA000 then "link"
      when 0x4000 then "directory"
      else             "file"
      end
    end

    private def dest_stat_fields(dest : String) : NamedTuple(size: Int64, uid: Int64, gid: Int64, owner: String, group: String, mode: String, state: String)
      result = remote_exec("stat -c '%s|%u|%g|%U|%G|%a|%f' #{shell_single_quote(dest)} 2>/dev/null")
      fields = result[:stdout].strip.split("|")

      if result[:exit_code] == 0 && fields.size == 7
        {
          size:  fields[0].to_i64,
          uid:   fields[1].to_i64,
          gid:   fields[2].to_i64,
          owner: fields[3],
          group: fields[4],
          mode:  "0#{fields[5]}",
          state: dest_state(fields[6]),
        }
      else
        {size: 0_i64, uid: 0_i64, gid: 0_i64, owner: "", group: "", mode: "", state: "directory"}
      end
    end
  end
end

# Plugin entry point
input = STDIN.gets_to_end
config = JSON.parse(input)

plugin = Krikri::UnarchivePlugin.new(config)
plugin.run
