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
  #   dest CONTAINS) - matches ansible-playbook's actual behavior
  #   (verified against unarchive.py's own post-extraction
  #   `set_fs_attributes_if_different` walk over files_in_archive plus
  #   the top-level archive folders, ansible#35426), even though its
  #   OWN return value shape (`mode`/`owner`/`group`/`uid`/`gid`) only
  #   ever describes dest itself, not each member. dest ITSELF is
  #   never touched: Ansible requires it to already exist and
  #   leaves its attributes alone.
  #
  # Archive contents are attacker-controlled whenever src: is (a
  # remote_src archive, a downloaded URL, a release artifact from a
  # compromised build), so every path derived from a member name is
  # containment-checked against dest (see contained_member_path) and
  # never dereferenced through a symlink member:
  # - chown/chgrp run with -h (Ansible's set_owner_if_different /
  #   set_group_if_different always use os.lchown, never following a
  #   link), so an archive can't redirect an owner:/group: change onto
  #   an arbitrary file outside dest via a symlink member;
  # - chmod never runs against a symlink member (Ansible's
  #   set_mode_if_different chmods through the link and then RESTORES
  #   the underlying mode; net effect on the target is unchanged, so
  #   never touching it at all reaches the same end state without the
  #   transient write);
  # - members whose normalized path lands outside dest (or on dest
  #   itself with stripping active) are dropped from BOTH the
  #   attribute pass and the zip idempotency comparison - GNU tar
  #   refuses `..` members at extraction anyway and Info-ZIP unzip
  #   strips them (with a warning, and exit code 1 that Ansible
  #   fails the task on - which is why extract_zip doesn't use -q:
  #   `-q` suppresses that very warning and unzip then exits 0,
  #   letting a hostile zip "succeed" into the attribute pass), but
  #   the member LISTING still carries the raw names.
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
  #   `--strip-components=1`) AND to `unzip` for zip archives, exactly as
  #   Ansible does (unarchive.py's ZipArchive#unarchive extends
  #   `[unzip, '-o']` with extra_opts). Not forwarding them to unzip left
  #   mullholland.rclone's `extra_opts: [-j, -o]` extraction nested under
  #   the archive's own top-level directory instead of junked to basenames
  #   (issue #1200): the role's later `copy: src=/tmp/rclone` then failed
  #   with "Source /tmp/rclone not found" where Ansible succeeded.
  #
  # remote_src (default false, Ansible's own default too) - a
  # controller-side src: path is transparently SCP'd to a remote scratch
  # path before this plugin ever runs (see TaskExecutor#stage_unarchive_
  # remote_src, the same mechanism copy: uses); this plugin itself always
  # just reads src: from wherever it's actually executing, same as
  # Ansible's module does once the action-plugin layer has already
  # staged the file.
  #
  # Accepted without effect (all read via the same unknown-key-tolerant
  # @params Hash every plugin already uses, so a real playbook passing
  # any of these no longer needs param-rejection tolerance from this
  # engine):
  # - `copy` - unarchive's OLDER, mutually-exclusive-with-remote_src:
  #   param spelling (confirmed via `ansible-doc unarchive`): `copy:
  #   true` (the default) means the same as `remote_src: false` (src:
  #   is a controller path, copied to the target first); `copy: false`
  #   means the same as `remote_src: true` (src: is already on the
  #   target). Read straight through by executor_task_exec.cr's
  #   `stage_unarchive_remote_src` for that controller-vs-target
  #   staging decision (round 812047, CVi.thanos - `copy: no` treated
  #   as remote_src: false there failed a task Ansible succeeds);
  #   this plugin itself never reads it, since staging already resolved
  #   src: to wherever it actually needs to be read from by the time
  #   this process runs.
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

      # Real bug found benchmarking geerlingguy.node_exporter's own
      # "Download and unarchive node_exporter into temporary location."
      # task: `src: "{{ node_exporter_download_url }}"` (a real HTTPS
      # URL) with `remote_src: true`. Ansible's own unarchive
      # module explicitly documents this combination - "If remote_src
      # is yes and src contains ://, the remote machine will download
      # the file from the url first" - previously entirely
      # unimplemented here (the class doc above's own claim that
      # remote_src "has no effect" was simply wrong for this case):
      # `src` went straight to `remote_file_exists?`, which checks for
      # a local FILE PATH on the target, always false for a URL,
      # failing every such task outright with "Source ... failed to
      # transfer" even though the URL itself was perfectly reachable.
      #
      # Ansible's unarchive ACTION plugin stats dest before the module ever
      # runs; a URL src: is only fetched later, INSIDE the module. A role
      # unarchiving a 522-dead download into a missing dest therefore
      # reports the dest error, not "Failure downloading ..." (issue #1255).
      #
      # This gate is ActionBase._remote_expand_user's (`echo ~<user>`,
      # the remote user's passwd home, never $HOME), while the module
      # below re-expands the RAW dest with os.path.expanduser ($HOME) -
      # the #3106 matrix saw real report "dest '<passwd home>/x' must be
      # an existing dir" here and "Destination '<HOME>/x' is not a
      # directory" from the module on the same task.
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

    # Ansible's unarchive module main() itself warns on every result the
    # MODULE produces (success, changed, or any module-level failure -
    # missing src, failed URL fetch, handler lookup, dest not a dir) when
    # dest is relative. The module only runs after the action-plugin gates,
    # so a gated failure (controller src lookup miss, dest not an existing
    # dir) never carries the warning, and the creates:-skip and
    # bool-validation failures don't either (they short-circuit before
    # main()'s warning site).
    # The resolved path is os.path.abspath(dest) - normpath's, so `dest:
    # files/packs/` reports ".../files/packs" without the trailing slash -
    # which is command_dest (same comment below applies here too).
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
    # Found via opsta.etcd (issue #993), whose extract_results.cmd
    # differed from real's by that one trailing slash.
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

      # skipped: true - finish_single_task turns this into
      # ansible's "skipping: [host]" display + skipped= accounting.
      # Without it the skip displayed as `ok:` with the message as
      # body and counted ok=1, off-by-one vs Ansible's recap on
      # every creates:-guarded unarchive (cloudalchemy.node_exporter /
      # mysqld_exporter, round 195 re-verification: crystal ok=14/17
      # skipped=2/15 where Ansible ok=13/16 skipped=3/16 - same
      # skip, different counter).
      PluginResult.new(changed: false, failed: false, msg: "skipped, since #{expanded_creates} exists", skipped: true)
    end

    # The action plugin refuses a URI src when remote_src is falsy
    # (action/unarchive.py: "Unsupported option, an URI src (%s) is only
    # supported when remote_src is True"), BEFORE its dest gate and
    # after its creates: short-circuit - which is why execute runs this
    # between those two rather than in the module body. mask_url covers
    # any credentials (verified vs 2.21.6 in the #3106 matrix: a
    # `src: http://...` without remote_src failed with exactly this text
    # while this engine downloaded the URL and reported changed).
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

    # The module body's own dest check (unarchive.py main(): `if not
    # os.path.isdir(b_dest)` over the abspath of the os.path.expanduser
    # dest) - reachable only after the action gate passed, i.e. when the
    # two expansions disagree (#3106 matrix's q1 shape: the passwd home
    # HAS the dir, $HOME does not - real reports this module failure
    # where the action message would have named the other home). nil
    # when the dest is a directory. main() warns on a relative dest at
    # its very top, before this check - so the failure result carries
    # the warning like every other module-body result.
    private def dest_not_a_directory_result(dest : String) : PluginResult?
      return nil if remote_dir_exists?(command_dest(dest))

      result = PluginResult.new(changed: false, failed: true, msg: "Destination '#{dest}' is not a directory")
      with_relative_dest_warning(result, dest)
    end

    # Returns {src, tmp_download_path} on success, or a failed
    # PluginResult when a URL src: failed to download.
    private def resolve_src(src : String) : PluginResult | {String, String?}
      # fetch_file's dispatch is `'://' in src` - any scheme, not just
      # http(s): a `file://` src is served by urllib's FileHandler and
      # lands in the module's tmpdir like any other download (the #3106
      # matrix: real extracted `src: file://<abs>.tar` with remote_src:
      # true where this engine reported "Source 'file://...' does not
      # exist").
      return {src, nil} unless src.includes?("://")

      # Ansible's unarchive downloads URL srcs into its own module
      # tmpdir and echoes that staged path back as `src` - including
      # inside 'Failed to find handler for "<src>"' - so stage in the
      # same shape (see copy.cr's staged_src_echo for the tmpdir
      # shape; remote_tmp defaults to ~/.ansible/tmp of the user this
      # plugin process runs as). The file itself is still pre-created
      # O_EXCL + 0600 rather than written through a bare open: a
      # symlink planted at the download path would otherwise be
      # followed, so a planted path fails loudly instead of being
      # written through.
      tmpdir = expand_tilde("~/.ansible/tmp/ansible-tmp-#{sprintf("%.7f", Time.local.to_unix_f)}-#{Process.pid}-#{Random.rand(100_000_000_000_000..999_999_999_999_999)}")
      Dir.mkdir_p(tmpdir, mode: 0o700)

      # fetch_file (ansible/module_utils/urls.py) names the staged
      # tempfile after the URL basename's last two suffix components
      # (_split_multiext, count=2), NOT os.path.splitext - the splitext
      # form would keep ".tar" in the prefix and read
      # ...tar<rand8>.gz, and since this staged path comes back as
      # `src` in unarchive's output (see the block comment above),
      # getting it wrong is visible to the byte-comparison rounds.
      basename = File.basename(URI.parse(src).path || src)
      stem, ext = UnarchivePlugin.split_multiext(basename)

      tmp_download_path = create_staged_download(tmpdir, stem, ext)
      unless tmp_download_path
        Dir.delete(tmpdir) rescue nil
        return PluginResult.new(changed: false, failed: true,
          msg: Krikri.unarchive_source_failure_message(src, remote_src: false, detail: "unable to create a temporary file"))
      end

      begin
        PluginHelpers::HTTPDownload.download(src, tmp_download_path, download_options)
      rescue ex
        File.delete(tmp_download_path) rescue nil
        Dir.delete(tmpdir) rescue nil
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

    # The MODULE's own source check, run only after the action plugin's dest
    # gate above has passed. Its failure is an ordinary module failure -
    # which Ansible's executor DOES retry (live-verified vs 2.19.11).
    #
    # A missing src is worded by unarchive.py's own main(), which picks
    # between two messages on remote_src: a falsy one (src: was supposed to
    # be copied over from the controller, so it never made it) is "failed to
    # transfer", a truthy one is "does not exist". smsilva.ansible_oracle_xe
    # hit the second with `remote_src: yes` on an archive its earlier copy:
    # never placed on the target (issue #997, live-verified vs 2.19.11). The
    # wording itself lives in Krikri.unarchive_source_failure_message, the
    # one place this module's missing-source outcome is described.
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

    # remote_src as the MODULE sees it, i.e. after Ansible's unarchive action
    # plugin has rewritten a `copy:` argument into it. copy: is unarchive's
    # older, mutually-exclusive spelling and inverted (`copy: no` means
    # remote_src: true, live-verified vs 2.19.11), and the action plugin
    # reads it through boolean(strict=False), so any spelling that is not
    # explicitly true counts as falsy. krikri has no action layer left to do
    # that rewrite (stage_unarchive_remote_src only consults copy: to decide
    # whether to stage at all), so it happens here.
    private def remote_src_param? : Bool
      if copy = @params["copy"]?
        return !true?(copy)
      end
      true?(@params["remote_src"]?)
    end

    private def cleanup_after_unarchive(tmp_download_path : String?, original_src : String, src : String) : Nil
      if tmp_download_path
        File.delete(tmp_download_path) if File.exists?(tmp_download_path)
        # resolve_src staged the URL download inside the ansible-tmp
        # module dir it created; drop that dir too once the file is
        # gone (rmdir only succeeds when empty, so best-effort is safe).
        tmpdir = File.dirname(tmp_download_path)
        if File.basename(tmpdir).starts_with?("ansible-tmp-")
          begin
            Dir.delete(tmpdir)
          rescue
            nil
          end
        end
      end
      # __cleanup_after_unarchive - set by TaskExecutor#stage_unarchive_
      # remote_src when src: named a controller-side path (unarchive's
      # own Ansible default, remote_src: false) that had to be
      # SCP'd to a remote scratch path first, same reasoning as copy:'s
      # own __cleanup_after_copy. Best-effort.
      if @params["__cleanup_after_unarchive"]? == "true"
        File.delete(original_src) rescue nil
      end
      # stage_controller_src's own ansible-tmp staging copy, never the
      # role's controller file itself (original_src == src then).
      unless src == original_src
        File.delete(src) rescue nil
        staged_dir = File.dirname(src)
        Dir.delete(staged_dir) rescue nil if File.basename(staged_dir).starts_with?("ansible-tmp-")
      end
    end

    private def check_mode? : Bool
      true?(@params["_ansible_check_mode"]?)
    end

    # Whether real's pick_handler zip half would claim the archive:
    # ZipArchive needs unzip AND zipinfo on PATH plus a clean `unzip -l
    # <src>` (its can_handle_archive binaries tuple), ZipZArchive needs
    # only unzip (its tuple names it twice) plus `unzip -Zl` announcing
    # zipinfo support (unarchive.py: ZipZArchive#can_handle_archive).
    # The check-mode gtar skip fires only when NEITHER handler claims
    # the archive.
    @zip_handler_class_cache = {} of String => String
    @tar_handler_class_cache = {} of String => String
    @tar_gnu_cache : {Bool, String?}? = nil

    private def find_bin_path(name : String) : String?
      out = remote_exec("command -v #{shell_single_quote(name)} 2> /dev/null")
      path = out[:stdout].strip
      out[:exit_code] == 0 && !path.empty? ? path : nil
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

    private def zip_handlers_can_handle?(src : String) : Bool
      !zip_handler_available(src).nil?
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
        probe = tar_list_probe(tar, flag, src, dest, extra_opts, excludes, include_files)
        next unless probe.exit_code == 0 && !probe.members.empty?
        @tar_handler_class_cache[src] = class_name
        @tar_zipflag_cache[src] = flag.empty? ? nil : flag
        return :tar
      end
      nil
    end

    # The CLASS NAME real's pick_handler hands back as res_args['handler']
    # - the winning entry of its fixed handler list, not a generic
    # archive kind. This engine models the whole tar family as one :tar
    # handler (whose compression flag comes from tar_zipflag's own
    # forced-gzip trial), so the class name follows that same trial:
    # TgzArchive is exactly the handler whose `tar --list -z` probe
    # succeeds, and every other readable tar is TarArchive, whose probe
    # carries no flag at all (GNU tar auto-detects compression on read,
    # so a .tar.bz2 lands on TarArchive, never TarBzipArchive). Reporting
    # "TgzArchive" for every tar made a printed or registered result
    # differ from real's on a plain .tar (issue #2650).
    private def handler_class_name(src : String, handler : Symbol) : String
      if handler == :zip
        return @zip_handler_class_cache[src]? || zip_handler_class
      end
      @tar_handler_class_cache[src]? || (tar_zipflag(src) ? "TgzArchive" : "TarArchive")
    end

    # ZipArchive needs BOTH the unzip and the zipinfo binaries; ZipZArchive
    # needs only unzip, plus `unzip -Zl` announcing zipinfo support
    # (unarchive.py's zip handler can_handle_archive pair, tried in that
    # order). A host without the standalone zipinfo binary therefore
    # reports ZipZArchive where this engine always said ZipArchive
    # (issue #2650); detect_handler only reaches :zip once `unzip -l` has
    # succeeded, which is the shared part of both probes.
    private def zip_handler_class : String
      zipinfo = remote_exec("command -v zipinfo 2> /dev/null")
      return "ZipArchive" if zipinfo[:exit_code] == 0 && !zipinfo[:stdout].strip.empty?
      remote_exec("unzip -Zl")[:stdout].downcase.includes?("zipinfo") ? "ZipZArchive" : "ZipArchive"
    end

    # pick_handler (unarchive.py) tries the handlers in the fixed order
    # [ZipArchive, ZipZArchive, TgzArchive, TarArchive, TarBzip, TarXz,
    # TarZstd] and collects one reason per failed handler, de-duplicated
    # (live-verified against 2.19.11's unarchive.py ~782-800/951-974/
    # 1022-1033). Two reason shapes:
    # - a handler whose binaries are missing entirely reports
    #   "Unable to find required '<a>' or '<b>' binary in the path."
    #   with ONLY the actually-missing names joined by "' or '" - the
    #   tar-family handlers' fixed spelling carries no trailing period;
    # - a handler whose binaries exist but whose listing probe fails
    #   reports 'Command "<binary path>" could not handle archive:
    #   <stderr>' (unzip -l for the zip handlers; for the tar family
    #   each handler's own `tar --list <flag>` probe, prefixed with
    #   'Unable to list files in the archive: '). Identical reasons
    #   dedup, as in real.
    private def handler_failure_reasons(src : String, dest : String) : Array(String) # ameba:disable Metrics/CyclomaticComplexity
      reasons = [] of String
      unzip = find_bin_path("unzip")
      zipinfo = find_bin_path("zipinfo")

      if unzip && zipinfo
        if reason = could_not_handle_reason("#{shell_single_quote(unzip)} -l", unzip, src)
          reasons << reason
        end
      else
        missing = [] of String
        missing << "unzip" unless unzip
        missing << "zipinfo" unless zipinfo
        reasons << "Unable to find required '#{missing.join("' or '")}' binary in the path."
      end

      if unzip
        listing = remote_exec("#{shell_single_quote(unzip)} -l #{shell_single_quote(src)}")
        if listing[:exit_code] != 0
          reasons << %(Command "#{unzip}" could not handle archive: #{listing[:stderr]})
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
            probe = tar_list_probe(tar_path, flag, src, dest, extra_opts, excludes, include_files)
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

    # Ansible's unarchive action plugin copies a controller-side src: into
    # `join_path(shell.tmpdir, 'source')` and hands the MODULE that path, so
    # every byte the module prints - `src`, extract_results.cmd, the
    # "failed to unpack %s to %s" head, 'Failed to find handler for "%s"'
    # (issue #112) - names the staged copy, never the path the play wrote.
    # It stages on a LOCAL connection too, where the "transfer" is just a
    # controller-side copy (issue #2314: cloudalchemy.systemd_exporter's
    # `delegate_to: localhost` unpack into /tmp reports "failed to unpack
    # ~/.ansible/tmp/ansible-tmp-<...>/source to /tmp" where krikri used to
    # name the role's own /tmp/systemd_exporter-0.4.0.linux-amd64.tar.gz).
    # By the time this runs the executor has made the bytes readable here,
    # either as its own uploaded scratch copy (__cleanup_after_unarchive,
    # safe to consume) or as the role's controller file itself on a local
    # connection (must survive, so it is copied) - the flag
    # __original_src_basename marks both.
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
      rescue
        # Best effort: a home krikri cannot write to still extracts from
        # wherever the bytes already are, as it did before.
        File.delete(staged) rescue nil
        src
      end
    end

    private def move_source(from : String, to : String) : Bool
      File.rename(from, to)
      true
    rescue
      false
    end

    private def could_not_handle_reason(command : String, binary_path : String, src : String) : String?
      out = remote_exec("#{command} #{shell_single_quote(src)}")
      return nil if out[:exit_code] == 0
      %(Command "#{binary_path}" could not handle archive: #{out[:stderr]})
    end

    # A list-typed param arrives in one of two shapes depending on how
    # the task wrote it: a LITERAL YAML list (`extra_opts:
    # ['--strip-components=1']`) is comma-joined by playbook_parser.cr's
    # own #stringify_value at parse time (the convention every plugin's
    # list params already expected) - but a `{{ }}`-TEMPLATED expression
    # that resolves to an array at runtime (`extra_opts: "{{
    # _common_binary_unarchive_opts | default(omit, true) }}"`,
    # prometheus.prometheus._common's own real-world shape) instead goes
    # through VariableLookup#format_value, which renders an Array as
    # `value.to_json` - a JSON-array STRING (`["--strip-components=1"]`),
    # a completely different, unrelated text convention. Splitting THAT
    # on "," produced one garbage element still wrapped in `["..."]`,
    # which `tar_flags` then appended verbatim to the `tar --compare`/
    # `--extract` command lines - a syntactically broken command whose
    # stderr didn't match any of tar_changed?'s known warning patterns,
    # so extraction was silently treated as already up to date and never
    # ran at all. Real bug found live-verifying prometheus.prometheus.
    # node_exporter: the archive downloaded and passed its checksum
    # check, but nothing was ever actually unpacked.
    private def parse_list_param(raw : String?) : Array(String)
      return [] of String unless raw
      if raw.starts_with?('[')
        (Array(String).from_json(raw) rescue nil).try { |parsed| return parsed }
        # ONLY valid JSON - never a Python-repr repair pass. A value that
        # merely LOOKS like a container (a literal `exclude: "['x']"`
        # string, or a `{% if %}...{% else %}['x']{% endif %}` block's
        # rendered output) is a plain STRING in ansible-core -
        # native typing requires the template's whole AST to be one
        # output node wrapping one expression, so block-tag output is
        # never re-parsed (live-verified vs ansible-playbook 2.19.11,
        # see apt.cr's parse_package_names). A whole-value `{{ list_var }}`
        # container arg arrives as the double-quoted JSON the wire
        # serialized it to (see substitute_task_params's
        # whole-single-span comment), which the plain JSON parse above
        # already handles; anything else falls through to the comma
        # split, matching Ansible's own comma-split of a plain
        # string list param.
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

    # Check mode never reaches extraction, and for the tar family it
    # never even reads the archive: pick_handler (unarchive.py) probes
    # [ZipArchive, ZipZArchive] first, and the moment it instantiates
    # TgzArchive (or any Tar* subclass) TgzArchive.__init__ exits
    # skipped=True ("remote module (...) does not support check mode
    # when using gtar"). That exit sits BEFORE the "Failed to find
    # handler" failure, so under --check ANY archive the zip handlers
    # cannot claim is a plain skip (nabello.install_pecl_php_extension
    # round 29903295, issue #1054: ansible showed `skipping:` where
    # this engine reported ok on the .tgz extract task).
    private def check_mode_skip_result(src : String) : PluginResult?
      return nil unless check_mode? && !zip_handlers_can_handle?(src)
      PluginResult.new(changed: false, failed: false, skipped: true,
        msg: "remote module (ansible.legacy.unarchive) does not support check mode when using gtar")
    end

    private def extract_and_report(src : String, dest : String, handler : Symbol) : PluginResult # ameba:disable Metrics/CyclomaticComplexity
      exclude = parse_list_param(@params["exclude"]?)
      include_files = parse_list_param(@params["include"]?)
      keep_newer = true?(@params["keep_newer"]?, default: false)
      list_files = true?(@params["list_files"]?, default: false)
      # extra_opts - passed straight through to `tar`, Ansible's own
      # documented behavior (raw flags like `--strip-components=1`, the
      # standard way to unpack a GitHub-release-style tarball whose
      # single top-level directory shouldn't be preserved). Previously
      # entirely unimplemented (silently dropped) - a role using it
      # unpacked WITH the top-level directory still present, so every
      # path the role expected directly under dest/ (robertdebock.
      # phpmyadmin's own dest/index.php) was actually one level deeper
      # and missing.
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

      # Real's res_args['files'] IS handler.files_in_archive - the very
      # list its attribute pass then walks - so it carries that list's
      # include:/exclude: filtering, its --show-transformed-names
      # (--strip-components) names and tar's unanchored --exclude
      # matching. Listing the raw archive instead made a
      # `list_files: true` task report the members its own exclude: had
      # just kept out of the extraction (issue #2650).
      files = list_files ? attribute_member_names(handler, src) : nil

      # Ansible's registered unarchive result runs handler, dest, src, then
      # extract_results (only on the changed path - res_args gets it
      # inserted before changed), changed, files (only with list_files),
      # then add_path_info's uid/gid/owner/group/mode/state/size -
      # live-verified vs 2.19.11 via `{{ r | to_json }}` for both the
      # extract and the already-extracted rerun.
      #
      # extract_results carries the extraction command's
      # {cmd, rc, out, err} on the changed path only (unarchive.py's
      # `res_args['extract_results'] = handler.unarchive()`) - the
      # unchanged path keeps it absent, matching real. Leaving it out
      # used to make `changed_when: result.extract_results.rc != 0`
      # fatal with "object of type 'dict' has no attribute
      # 'extract_results'" (marverix.chromium's tasks/download.yml).
      #
      # `files` is likewise ONLY present with list_files: true
      # (`if module.params['list_files']: res_args['files'] = ...`) - real
      # omits the key entirely otherwise, where this engine used to carry
      # `files: []` into every registered dump (#3106 kpg row: the same
      # `{{ r | to_json }}` shape showed krikri's empty list three dumps
      # deep and real showed no key at all).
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
      # Real unarchive's pick_handler composes its failure as
      # 'Failed to find handler for "<src>". Make sure the required
      # command to extract the file is installed.\n<reasons>' - the
      # head is deterministic; the reason list after it is NOT ordered
      # (2.14 collects the per-handler probe reasons into a Python
      # set, so even real-vs-real ordering shuffles run to run), so
      # the reasons are appended in handler order with duplicates
      # dropped - the only stable replica. Found via the podman-diff
      # unarchive_edge_cases E6 harness case, where this engine said
      # "Unsupported archive format for <src>" instead.
      # *src* is already the staged copy for a controller-side src: (see
      # stage_controller_src), which is the path real's module reports.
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
      # Real unarchive.py collects the handler's {cmd, rc, out, err}
      # return into res_args BEFORE deciding how to report it, so the
      # same dict rides both the success result and the failure
      # fail_json(msg="failed to unpack %s to %s" % (src, dest),
      # **res_args) - a failing extraction still reports the exact
      # command, rc and output that produced it.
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
      # Real's fail_json (unarchive.py:1134) runs add_path_info over the
      # result, so the fatal output also carries the DEST's stat fields
      # - the captured real output for igor_nikiforov.etcd's failed
      # extraction (issue #528) reads {"changed": false, "dest": ...,
      # "extract_results": {...}, "gid": 0, "group": "root", "handler":
      # "TgzArchive", "mode": "0755", "msg": "failed to unpack ... to
      # /usr/bin", "owner": "root", "size": 4096, "src": ...,
      # "state": "directory", "uid": 0}, i.e. the same add_path_info
      # block the success path carries (dest is guaranteed an existing
      # directory by the earlier gate - or a symlink to one, which that
      # block states as the link it lstats).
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

    private def members(handler : Symbol, src : String) : Array(String)
      cmd = handler == :tar ? "tar tf #{shell_single_quote(src)}" : "unzip -Z1 #{shell_single_quote(src)}"
      remote_exec(cmd)[:stdout].split("\n").map(&.strip).reject(&.empty?)
    end

    # Real resolves the tar binary through get_bin_path('gtar') with a
    # 'tar' fallback - always an ABSOLUTE path - and then runs every tar
    # command with that resolved path as argv[0] (unarchive.py's
    # TgzArchive#can_handle_archive/unarchive/is_unarchived). Two
    # observable consequences: every reported cmd carries the absolute
    # path ("/usr/bin/tar"), and tar's own stderr is prefixed with that
    # same path ("/usr/bin/tar: ..."), because tar echoes argv[0] -
    # found via igor_nikiforov.etcd's failed extraction (issue #528),
    # whose extract_results.err reads "/usr/bin/tar: etcdctl: Cannot
    # change ownership ..." where this engine used to report "tar: ...".
    private def tar_bin : String?
      out = remote_exec("command -v gtar 2>/dev/null || command -v tar 2>/dev/null")
      path = out[:stdout].strip
      out[:exit_code] == 0 && !path.empty? ? path : nil
    end

    # Real picks the tar flavour by TRIAL, not by filename (pick_handler
    # tries TgzArchive before TarArchive, and each can_handle_archive
    # probes with its own zipflag): -z rides the --diff/--extract
    # commands exactly when a forced-gzip listing (`tar tzf`) succeeds,
    # never otherwise - a plain .tar must NOT get -z (`gzip: stdin: not
    # in gzip format`, rc=2) or is_unarchived reads the failure as
    # "nothing differs", extraction is skipped and the attribute pass
    # find-globs over paths that were never extracted. Memoized per src:
    # one probe result is shared by the --diff and --extract commands.
    @tar_zipflag_cache = {} of String => String?
    @system_umask : Int32?

    private def tar_zipflag(src : String) : String?
      return @tar_zipflag_cache[src] if @tar_zipflag_cache.has_key?(src)
      tar = tar_bin || "tar"
      flag = remote_exec("#{shell_single_quote(tar)} tzf #{shell_single_quote(src)} > /dev/null 2>&1")[:exit_code] == 0 ? "-z" : nil
      @tar_zipflag_cache[src] = flag
      flag
    end

    # Real's TgzArchive builds its tar commands as ONE argv list shared
    # between is_unarchived (--diff) and unarchive (--extract):
    # [tar, <op>, -C, dest, <zipflag>] (the zipflag only when the
    # handler's forced-gzip listing trial succeeded - see tar_zipflag)
    # then, in this order,
    # --show-transformed-names + extra_opts (only when extra_opts is
    # non-empty), --owner=/--group= (independently of extra_opts),
    # --keep-newer-files, the --exclude= patterns, -f src and the
    # include_files operands. That same list is what the result reports
    # as extract_results.cmd - a JSON ARRAY, not a shell-quoted string
    # (issue #528) - so it is built once here and shell-quoted only at
    # the remote_exec boundary.
    #
    # A task-given owner:/group: goes straight to tar itself
    # (--owner=/--group= on the --extract command), so ownership is
    # applied AT EXTRACTION - to every path tar creates, including
    # intermediate directories the archive's own listing never mentions
    # as entries (a tarball built without explicit directory members,
    # e.g. apache-zookeeper-*.tar.gz: only its FILES are listed, yet
    # real's extraction still owner-adjusts the directories tar
    # synthesizes around them). The post-extraction pass
    # (apply_dest_attributes) only ever walks LISTED members plus the
    # top-level folders, so without these flags an unlisted intermediate
    # dir kept the archive's own embedded uid/gid (round 5420000,
    # bilalcaliskan.zookeeper: the extracted top dir stayed root-owned -
    # uid 1000 embedded in the tarball - and the role's later `file:
    # state=directory owner:` task reported changed where real reported
    # ok). GNU tar ignores --owner/--group it cannot apply (a non-root
    # run silently extracts as the invoking user, rc=0), so this is safe
    # to pass whenever the task names them - the post pass still
    # surfaces a real chown failure as a task failure, exactly like
    # real's set_fs_attributes_if_different does.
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

    # A meaningful-difference line from `tar --compare`'s own output -
    # matches Ansible's TgzArchive#is_unarchived exactly (down to
    # the regex set), NOT a raw exit-code check. GNU tar's own exit code
    # from --compare is nonzero for CATEGORIES of output krikri-playbook
    # must NOT treat as "changed": most notably the bogus "Cannot stat:
    # No such file or directory" warning `--strip-components` itself
    # always emits for the now-empty top-level path it stripped away -
    # real bug found benchmarking robertdebock.phpmyadmin's own
    # extra_opts: ['--strip-components=1'] unpack, previously always
    # non-idempotent (every rerun re-extracted and reported changed:
    # true) purely because of that one benign warning line, verified via
    # ansible-playbook staying changed: false on the identical
    # rerun.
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

      # Ansible's own TgzArchive#is_unarchived (unarchive.py) only
      # treats a Uid/Gid/Mode-differs line as a real change when the
      # matching owner:/group:/mode: param was NOT itself given on the
      # task - when it WAS given, `set_fs_attributes_if_different()` is
      # trusted to already have applied it, and re-flagging the same diff
      # every run (since the archive's OWN embedded mode/ownership never
      # matches an explicit override) would make the task permanently
      # non-idempotent. Real bug found benchmarking prometheus.prometheus.
      # alertmanager round 134: its own `mode: 0755` unarchive task
      # re-extracted (changed: true) on every single rerun purely because
      # LICENSE/NOTICE/alertmanager.yml's archived mode (0644) differed
      # from the 0755 krikri-playbook (correctly) chmod'd them to.
      #
      # A Uid/Gid-differs line is furthermore only meaningful at ALL when
      # `is_unarchived` itself is running as root (`if run_uid == 0 and
      # not self.file_args['owner'] and OWNER_DIFF_RE...` in unarchive.py -
      # note the `run_uid == 0` half, not just the owner/group check).
      # Extracting as a non-root user can never set arbitrary file
      # ownership anyway (every extracted file ends up owned by the
      # extracting user regardless of what the archive itself records),
      # so a Uid/Gid mismatch against the archive's OWN embedded owner is
      # neither a real change nor fixable - Ansible ignores it
      # entirely in that case. Found via `juju4.polarproxy` (RHEL-family
      # round 60152), whose `unarchive: {mode: '0755', remote_src: true}`
      # (no owner:/group: given) runs under `become_user:` (a non-root
      # system user): this engine reported `changed: true` on every warm
      # rerun purely from "Uid differs"/"Gid differs" lines against the
      # archive's embedded (irrelevant, unreachable-as-non-root) owner,
      # while ansible-playbook, running as that same non-root user,
      # never even looks at them. Verified live: extracting the real
      # PolarProxy tarball as a non-root become_user and running `tar
      # --compare` reproduces exactly these two line kinds alongside
      # `Mode differs`, on every single file.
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
    private alias ZipStat = NamedTuple(size: Int64, uid: Int64, gid: Int64, mode: Int32, mtime: Int64, kind: Char)

    private def zip_effective_excludes : Array(String)
      @zip_effective_excludes || parse_list_param(@params["exclude"]?)
    end

    private def zipinfo_prefix : {String, String}
      if cached = @zipinfo_prefix
        return cached
      end
      out = remote_exec("command -v zipinfo 2>/dev/null")
      path = out[:stdout].strip
      @zipinfo_prefix = if out[:exit_code] == 0 && !path.empty?
                          {path, ""}
                        else
                          {unzip_bin, "-Zl"}
                        end
    end

    # unarchive.py's ZipArchive#is_unarchived, including its itemized
    # "--diff"-style `diff` string and its keep_newer excludes mutation.
    private def inspect_zip(src : String, dest : String, exclude : Array(String), include_files : Array(String), keep_newer : Bool) : ZipInspection # ameba:disable Metrics/CyclomaticComplexity
      excludes = exclude.dup
      bin, flag = zipinfo_prefix
      argv = [bin]
      argv << flag unless flag.empty?
      argv << "-T" << "-s" << src
      unless exclude.empty?
        argv << "-x"
        argv.concat(exclude)
      end
      argv.concat(include_files) unless include_files.empty?
      listing = remote_exec(argv.map { |part| shell_single_quote(part) }.join(" "))
      changed = listing[:exit_code] != 0
      diff = String::Builder.new
      run_uid = LibC.getuid.to_i64
      run_gid = LibC.getgid.to_i64
      run_owner = zip_username_for_uid(run_uid)
      run_group = zip_groupname_for_gid(run_gid)
      desired_uid, desired_gid = zip_desired_ownership
      desired_owner = zip_username_for_uid(desired_uid)
      desired_group = zip_groupname_for_gid(desired_gid)
      groups = zip_run_groups
      listing[:stdout].each_line do |line|
        pcs = line.lstrip.split(/\s+/, 8)
        next unless pcs.size == 8
        perms = pcs[0]
        next unless perms.size.in?(7, 8, 10)
        next unless "dl-?".includes?(perms[0]) && perms[1..].chars.all? { |perm_char| "rwxstah-".includes?(perm_char) }
        next unless pcs[6].size == 15
        ztype = perms[0]
        path = pcs[7]
        size = pcs[3].to_i64
        timestamp = ansible_zip_epoch(pcs[6])
        next if excludes.includes?(path)
        ftype = if path.ends_with?('/')
                  'd'
                elsif ztype == 'l'
                  'L'
                elsif ztype == '-' || ztype == '?'
                  'f'
                else
                  next
                end
        dest_path = contained_member_path(dest, path)
        next if dest_path.nil?
        stat = zip_member_lstat(dest_path)
        unless stat
          changed = true
          diff << ">#{ftype}++++++.?? #{path}\n"
          next
        end
        if ftype == 'd' && stat[:kind] != 'd'
          changed = true
          diff << "c#{ftype}++++++.?? #{path}\n"
          next
        end
        if ftype == 'f' && stat[:kind] != 'f'
          changed = true
          diff << "c#{ftype}++++++.?? #{path}\n"
          next
        end
        if ftype == 'L' && stat[:kind] != 'l'
          changed = true
          diff << "c#{ftype}++++++.?? #{path}\n"
          next
        end
        itemized = ".#{ftype}.......??".chars
        change = false
        if stat[:kind] == 'f'
          if keep_newer
            if timestamp > stat[:mtime]
              change = true
              itemized[4] = 't'
            elsif timestamp < stat[:mtime]
              excludes << path
              next
            end
          elsif timestamp != stat[:mtime]
            change = true
            itemized[4] = 't'
          end
          if size != stat[:size]
            change = true
            itemized[3] = 's'
          end
          if zip_content_changed?(src, dest_path, path)
            change = true
            itemized[2] = 'c'
          end
        end
        if ftype != 'L'
          target_mode = zip_inspect_target_mode(perms, ztype, path, stat[:mode])
          if target_mode.is_a?(PluginResult)
            return ZipInspection.new(changed: true, diff: "", excludes: excludes, failure: target_mode)
          end
          if target_mode != stat[:mode]
            change = true
            itemized[5] = 'p'
          end
        end
        if run_uid != 0 && (desired_owner != run_owner || desired_uid != run_uid)
          return ZipInspection.new(changed: true, diff: "", excludes: excludes,
            failure: PluginResult.module_crash("Cannot change ownership of #{path} to #{desired_owner}, as user #{run_owner}"))
        end
        if stat[:uid] != desired_uid
          change = true
          itemized[6] = 'o'
        end
        if run_uid != 0 && (desired_group != run_group || desired_gid != run_gid) && !groups.includes?(desired_gid)
          return ZipInspection.new(changed: true, diff: "", excludes: excludes,
            failure: PluginResult.module_crash("Cannot change group ownership of #{path} to #{desired_group}, as user #{run_owner}"))
        end
        if stat[:gid] != desired_gid
          change = true
          itemized[6] = 'g'
        end
        if change
          changed = true
          diff << itemized.join << ' ' << path << '\n'
        end
      end
      ZipInspection.new(changed: changed, diff: diff.to_s, excludes: excludes, failure: nil)
    end

    private def zip_inspect_target_mode(perms : String, ztype : Char, path : String, current : Int32) : Int32 | PluginResult
      if mode = @params["mode"]?.presence
        return mode.to_i(8) if mode.matches?(/\A0?[0-7]{1,4}\z/)
        begin
          return resolve_symbolic_mode(current, mode)
        rescue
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
        sections = clause.split(/[+=-]/, remove_empty: true)
        users = sections.shift? || ""
        users = "ugo" if users.empty? || users == "a"
        return clause unless users.matches?(/\A[ugo]+\z/)
        sections.each { |perms| return clause unless perms.matches?(/\A[rwxXstugo]*\z/) }
      end
      nil
    end

    private def zip_member_lstat(path : String) : ZipStat?
      result = remote_exec("stat -c '%s|%u|%g|%a|%Y|%f' #{shell_single_quote(path)} 2>/dev/null")
      fields = result[:stdout].strip.split("|")
      return nil unless result[:exit_code] == 0 && fields.size == 6
      raw_mode = fields[5].to_i?(16) || 0
      kind = case raw_mode & 0xF000
             when 0x4000 then 'd'
             when 0x8000 then 'f'
             when 0xA000 then 'l'
             else             'o'
             end
      {
        size:  fields[0].to_i64,
        uid:   fields[1].to_i64,
        gid:   fields[2].to_i64,
        mode:  fields[3].to_i(8),
        mtime: fields[4].to_i64,
        kind:  kind,
      }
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

    private def zip_content_changed?(src : String, dest_path : String, member : String) : Bool
      archive_checksum = remote_exec("unzip -p #{shell_single_quote(src)} #{shell_single_quote(member)} 2>/dev/null | md5sum")[:stdout].strip
      dest_checksum = remote_exec("md5sum < #{shell_single_quote(dest_path)} 2>/dev/null")[:stdout].strip
      archive_checksum.split(" ").first? != dest_checksum.split(" ").first?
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
    # "YYYYMMDD.HHMMSS", clamp years before 1980 (the DOS timestamp
    # format's own floor) to 1980-01-01 and years past 2107 to
    # 2107-12-31 23:59:59, then time.mktime over a struct_time whose
    # tm_isdst is -1 ("match.groups() + (0, 0, -1)"). The -1 is what
    # lets libc resolve the zip's DST-less wall clock with the host's
    # own DST rules, so a warm rerun reports ok whenever the archive's
    # wall clock reads the way the host's zone renders the UT extra
    # field's epoch unzip restored (issue #2367: darkwizard242.vagrant's
    # EL extract, where forcing standard time put krikri's computed
    # epoch an hour off on a DST-zone host and re-extracted a file real
    # ansible left alone). A wall clock recorded in another zone still
    # mismatches, and real re-extracts then, by design.
    # (The 2038 clamp only fires on 32-bit time_t systems - ansible's
    # _y2038_impacted - and krikri targets 64-bit Linux, where it never
    # does.)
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

    # time.mktime's equivalent: local-TZ conversion with tm_isdst=-1, so
    # libc resolves the DST-less wall clock the same way ansible's
    # struct_time does (see #ansible_zip_epoch).
    # Runs in the plugin process's own local TZ - identical to the module
    # process's TZ for ansible_connection=local (the only case where the
    # archive and the compared files live on this machine anyway).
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
      if cached = @unzip_bin_cache
        return cached
      end
      out = remote_exec("command -v unzip 2>/dev/null")
      path = out[:stdout].strip
      @unzip_bin_cache = out[:exit_code] == 0 && !path.empty? ? path : "unzip"
    end

    private def extract_zip(src : String, dest : String, exclude : Array(String), include_files : Array(String), _keep_newer : Bool, extra_opts : Array(String) = [] of String) : NamedTuple(cmd: Array(String), exit_code: Int32, stdout: String, stderr: String)
      # No -q: Ansible invokes plain `unzip -o src -d dest`, and
      # Info-ZIP unzip exits 1 (warning) when it has to sanitize a
      # member - e.g. "skipped \"../\" path component(s)". -q suppresses
      # the warning AND the nonzero exit, so a zip-slip-shaped archive
      # extracted "successfully" here while Ansible failed the task
      # outright - and krikri's post-extraction attribute pass then ran
      # over the raw (unsanitized) member names. Matching Ansible's
      # exact invocation means matching its exact failure.
      #
      # The argv is real's own, in its own order (ZipArchive#unarchive):
      # the resolved binary, the overwrite flag, extra_opts, the archive,
      # the -x exclude list, the include operands, then -d <b_dest>.
      # extra_opts sit right after the overwrite flag, so `-j` really
      # does junk member paths down to basenames here. Reported verbatim
      # as extract_results.cmd, which is why it must be this list and not
      # a shell string.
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

    # Returns a failed PluginResult if any of owner:/group:/mode: fails
    # to apply, nil otherwise. Proactive-audit fix (same "real command
    # failure silently discarded" shape as apt_repository.cr's own
    # update_cache bug and sysctl.cr's own apply_kernel_value bug found
    # this round): applied to every extracted path, not just to dest
    # itself - Ansible's unarchive module does a final pass over
    # every extracted path when owner:/group:/mode: is given. Verified
    # live: robertdebock.nextcloud's `Install nextcloud` task (`owner:
    # www-data, group: www-data`) left the ENTIRE extracted tree
    # www-data:www-data on ansible-playbook (dest itself, every
    # subdirectory, every file down to AUTHORS) - krikri-playbook's own
    # previous `chown #{owner} #{dest}` (no `-R`) left everything but
    # dest itself still root:root, which then broke the role's own
    # downstream `occ` commands ("Cannot write into 'apps' directory")
    # since the role's own permissions pass only explicitly re-chowns
    # config.php/config/data, relying on unarchive's owner: for
    # everything else (apps/, 3rdparty/, etc).
    #
    # Ansible's own unarchive module applies owner:/group:/mode: to
    # every EXTRACTED path (dest/<member> for each archive member,
    # ansible#35426) on every run - including an already-extracted
    # rerun - and NEVER to dest itself, which it requires to already
    # exist and leaves at whatever attributes it had. This used to be
    # approximated with a blanket `find dest -mindepth 1 -exec ...` -
    # which reaches every extracted member correctly, but ALSO reaches
    # any pre-existing, unrelated file that already happened to live
    # under dest, which Ansible never touches. Found live via
    # buluma.daemonize (a 400-role regression sweep): its own
    # `get_url: {dest: /root/daemonize-X.tar.gz, mode: "0644"}` followed
    # by `unarchive: {dest: /root, mode: "0755"}` shares /root as BOTH
    # tasks' target directory - the blanket find chmod'd the just-
    # downloaded tarball (an unrelated sibling, not a member of the
    # archive being extracted) from 0644 to 0755, so get_url's own
    # idempotency check saw a corrupted mode on the next run and
    # reported changed: true where Ansible (which never touches
    # anything outside the archive's own member list) stayed unchanged.
    #
    # Fixed by applying attributes to each archive member's own
    # `dest/<member>` path explicitly (the same list `members` already
    # produces for `list_files:`, real tar/zip listings enumerate every
    # directory entry as well as every file, so no separate intermediate-
    # directory pass is needed) instead of walking dest itself. `find`
    # accepts multiple starting paths, so passing every member path as
    # its own start argument (plus `-maxdepth 0`, since each is already
    # a leaf as far as this find invocation is concerned - `members`
    # already recurses through the archive's own listing) keeps the
    # same `-exec ... +` batching the old blanket version relied on to
    # survive archives with many members, applied to an explicit
    # allowlist instead of an implicit "everything here" scan. The
    # member-path list itself is also chunked (MEMBER_CHUNK_SIZE) across
    # multiple `find` invocations - unlike the old single `dest` start
    # argument, a huge member count could otherwise itself blow past a
    # single command line's own length limit.
    MEMBER_CHUNK_SIZE = 200

    # GNU tar's own long option, and the name every accepted spelling
    # of it prefixes.
    STRIP_COMPONENTS_OPTION = "--strip-components"

    # Whether an extra_opts element names tar's strip option. Besides
    # the documented `--strip-components`, tar accepts the synonymous
    # `--strip` (`--strip=1`, jobscore.postgresql's own unpack) and any
    # unambiguous ABBREVIATION of the long name (`--strip-c=1`,
    # `--stri=1`) - each in the `=`-joined or the separate-value form.
    # Real tar applies the strip while LISTING too (unarchive.py's
    # files_in_archive passes `--show-transformed-names` the task's own
    # extra_opts), so Ansible's exploded-attribute pass sees the
    # flattened paths, where this engine - recognizing only
    # `--strip-components` - kept the wrapper dir and failed the whole
    # task with "Unexpected error when accessing exploded file."
    # (issue #2297).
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

    # extra_opts entries that AREN'T a tar flag (don't start with "-") are
    # positional MEMBER NAMES to tar itself - `tar --extract -f archive.tar
    # hugo` extracts only the "hugo" member (and, for a directory member,
    # everything nested under it), the exact mechanism darkwizard242.hugo's
    # own `extra_opts: [hugo]` uses to pull just one binary out of a
    # tarball that also ships README.md/LICENSE at the top level. tar_flags
    # already passes these through to the real extraction command
    # unchanged; apply_dest_attributes' own member list must respect the
    # same filter or it walks archive members that were never actually
    # extracted, failing every find with "No such file or directory"
    # (round 811222/811266: --strip-components=1's own fix at 0.9.1049
    # covered the OTHER extra_opts shape, path-prefix stripping, but not
    # this one - a real, separate use of the same param). Empty when
    # every extra_opts entry is a flag (the overwhelmingly common case),
    # meaning "no member filter, everything tar actually extracted counts".
    # The SPLIT flag-with-value form is not a member name either:
    # 0x0I.elasticsearch's own
    # `extra_opts: [--strip-components, '1']` put the VALUE "1" (a
    # non-flag element) into this filter, which no member matches
    # ("1" or "1/" appears in no archive), so the whole attribute pass
    # saw an empty member list and silently skipped chown/chgrp/chmod -
    # the extracted tree kept the archive's own uid/gid (round 1300009:
    # a later `file: state: directory` task had to fix the config dir's
    # ownership, reporting changed: true where Ansible reported ok).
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

    # Whether a member survives the extra_opts positional operands. tar
    # matches those exactly (or pulls in a named directory's contents) by
    # default, and as GLOB PATTERNS once --wildcards is given - the shape
    # igor_nikiforov.etcd's `--wildcards` + "*/etcd" operands use. Treating
    # those patterns literally matched no member at all, so real's
    # owner:/group:/mode: pass (which walks handler.files_in_archive, built
    # by tar's own listing WITH those operands) ran over the two extracted
    # binaries while this engine's ran over nothing: a warm rerun kept the
    # extraction's root-owned files and reported ok where real chown'd them
    # and reported changed (issue #2001).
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
        escaped = pattern.gsub(/[\\^$.|+(){}]/) { |special| "\\#{special}" }
          .gsub("*", ".*")
          .gsub("?", ".")
          .gsub("[", "\\[").gsub("]", "\\]")
        begin
          Regex.new("^#{escaped}$").matches?(member)
        rescue
          false
        end
      end
    end

    # tar's own --exclude is UNANCHORED: a pattern matches the member
    # itself, anything nested under a matching directory, and any
    # component-boundary suffix of the member (`exclude: [LICENSE]`
    # excludes `sing-box-1.14.3-linux-amd64-musl/LICENSE` without naming
    # the wrapper dir). Mirrored here for the tar handler's attribute
    # walk because the walk's member list comes from a plain `tar tf`,
    # not from tar's own --exclude-filtered listing - see
    # attribute_member_names for the round 5460257 failure this closes.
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

    # The on-disk path an archive member maps to under dest, or nil when
    # the member must NOT be touched on disk at all. Archive member names
    # are attacker-controlled (remote_src archives, downloaded URLs,
    # release artifacts), so:
    # - a leading '/' is stripped exactly the way GNU tar (--no-absolute-
    #   names), Info-ZIP unzip and Ansible's own TgzArchive#
    #   files_in_archive (`if filename.startswith('/'): filename =
    #   filename[1:]`) all treat absolute member names;
    # - a member whose normalized path is not dest or under dest is
    #   dropped outright - real tar refuses such members at extraction
    #   ("Member name contains '..'") and unzip strips them, but the
    #   member LISTING still carries the raw name, and feeding that raw
    #   name to find/chown/chmod used to let an archive direct attribute
    #   changes (as root, under become:) at arbitrary paths outside
    #   dest. The check is lexical (Path#normalize resolves '..' without
    #   touching the filesystem), matching how the extraction tools
    #   themselves sanitize; a dest reached THROUGH a symlinked parent
    #   is out of scope the same way it is for the extraction tools.
    # dest itself is a legitimate result (the self-referential "./"
    # member of a `tar czf x.tar.gz .` archive normalizes onto dest and
    # Ansible applies requested attributes to it - see the "./"
    # comment in apply_dest_attributes).
    private def contained_member_path(dest : String, member : String) : String?
      cleaned = member.lstrip('/')
      return nil if cleaned.empty?
      dest_norm = Path[dest].normalize.to_s
      path = Path[dest, cleaned].normalize.to_s
      return nil unless path == dest_norm || dest_norm == "/" || path.starts_with?("#{dest_norm}/")
      path
    end

    # The filtered, --strip-components-transformed member names real's
    # attribute pass walks (unarchive.py's files_in_archive: the archive
    # listing after extra_opts' --show-transformed-names transforms, the
    # include:/exclude: filters and real's own excludes prep). Split out
    # so both the per-member on-disk paths and the top-folder pass below
    # walk the exact same filtered set. A member that collapses onto dest
    # itself under stripping (the wrapper dir of a GitHub-release tarball,
    # or the leading "./" of a `-C src .` archive) comes back as "" - the
    # per-member pass maps that onto dest itself: tar extracts NOTHING
    # there, but the attribute list must still include dest - Ansible
    # lists the archive with `--show-transformed-names` + extra_opts, and
    # a fully-stripped member comes out as "" (file member) or "/"
    # (directory member), both of which its leading-'/' strip turns
    # into "" and `os.path.join(dest, "")` puts dest itself on the
    # attribute list (live-verified against ansible-core 2.19.11:
    # mode: "0750" over --strip-components=1 ends with dest itself
    # at 0750, exactly like every extracted member). Only the
    # EXtraction skips it - tar refuses a member left with no name.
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
        # include:/exclude: filter the EXTRACTION (tar member args / unzip
        # patterns) and real's attribute pass walks handler.
        # files_in_archive, which carries the SAME filter: tar --list
        # with member args lists only the matching members (plus the
        # contents of a matched directory), zip's files_in_archive
        # fnmatch-filters per member (unarchive.py). Without the filter
        # here the attribute pass walks members that were never
        # extracted, failing every find with "No such file or directory"
        # (round 2100210: alecunsolo.chezmoi's `unarchive: {include:
        # [chezmoi], owner: root, mode: "0755"}` into /usr/local/bin -
        # the tarball's untouched LICENSE/README.md/completions members
        # are not on disk). exclude: entries lose a trailing '/' like
        # real's own excludes prep.
        next nil if !include_files.empty? && !member_matches_any_pattern?(include_files, member, handler == :tar)
        # exclude: on the tar handler must mirror tar's own --exclude
        # semantics, which are UNANCHORED: a pattern matches the member
        # itself, anything nested under a matching directory, and any
        # component-boundary suffix of the member - `exclude: [LICENSE]`
        # excludes `sing-box-1.14.3-linux-amd64-musl/LICENSE` without
        # naming the wrapper dir. tar applies that to both --extract and
        # real's own files_in_archive listing (which reuses the same
        # --exclude flags), so an excluded member never reaches real's
        # attribute walk even when --strip-components would map it onto
        # an on-disk path. This member list comes from a plain `tar tf`
        # instead, so the exclusion is re-implemented here with the same
        # unanchored matching - the previous anchored name-only match let
        # stripped, excluded members survive onto the walk list and fail
        # every find with "No such file or directory" (round 5460257:
        # foi.sing_box's `exclude: [LICENSE]` + `--strip-components=1` +
        # mode: 0755 into /usr/local/bin; the wrapper-dir-relative
        # LICENSE was never extracted but became
        # find /usr/local/bin/LICENSE anyway). The zip handler keeps the
        # anchored per-name match: unzip's -x patterns match full member
        # paths, and real's ZipArchive fnmatches them the same way.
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
    # --strip-components stripping - split out of #apply_dest_attributes
    # purely to keep that method's own branching (owner:/group:/mode:
    # each independently optional) readable rather than tangled with
    # this stripping logic's own branches.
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
    # owner:/group:/mode: to over and above the member list itself
    # (unarchive.py's `top_folders` walk, ansible#35426): for every
    # transformed member containing a '/', the member's first path
    # component under dest. This is what makes an archive whose listing
    # carries only FILES (no explicit directory entries at all - e.g.
    # apache-zookeeper-*.tar.gz) still get its extracted top directory
    # owned/chmod'd like real: the directory itself is no member, but
    # every member under it names it as component zero, and a later
    # `file: state=directory owner:` over the top dir must find it
    # already right (round 5420000, bilalcaliskan.zookeeper - the top
    # dir stayed root-owned here while real's top-folder pass had
    # chown'd it, so real's file: task reported ok and krikri's
    # changed). Real joins these onto dest verbatim; the containment
    # check is kept anyway because a member that escapes dest (dropped
    # from the per-member pass for exactly that reason) must not
    # resurrect its first component as a find start argument here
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

    # Real's attribute pass (unarchive.py's main(): set_fs_attributes_
    # if_different over every listed member plus the top folders) ORs
    # each per-path fixup into res_args['changed'] - so a member whose
    # ownership/mode still differs from the task's request flips the
    # WHOLE task to changed: true even when is_unarchived's tar --diff
    # already said "up to date". That combination is exactly the warm
    # rerun of a FAILED extraction (issue #528, igor_nikiforov.etcd):
    # the failed cold run left the files extracted with ownership
    # unapplied, the warm --diff comes back clean because its
    # Uid/Gid-differs lines are deliberately exempted whenever the task
    # itself gives owner:/group: (trusting THIS pass to apply them), and
    # real then reports changed purely from the ownership fixup - with
    # no re-extraction, since unarchive.py only extracts when
    # is_unarchived reported False. This engine used to apply the same
    # chowns/chmods blindly and always return nil, reporting ok where
    # real reported changed.
    private def apply_dest_attributes(dest : String, handler : Symbol, src : String) : NamedTuple(error: PluginResult?, changed: Bool, exploded: {String, Int32}?)
      return {error: nil, changed: false, exploded: nil} unless @params["owner"]? || @params["group"]? || @params["mode"]?

      # A tar built via `tar czf archive.tar.gz -C src .` (archiving the
      # CURRENT directory) lists a leading self-referential "./" member
      # for the archived directory itself - `Path[dest, "./"]` normalizes
      # right back to dest. This is deliberately NOT filtered out:
      # Ansible (live-verified against ansible-core 2.19.11) DOES apply
      # a requested mode:/owner: to dest itself in this shape - dest at
      # 700, an archive whose own "./" entry records 775, and a task
      # requesting mode: "0644" all converge to dest ending up 644 (the
      # TASK's own requested mode - neither the pre-existing 700 nor the
      # archive's embedded 775). Ansible treats "./" as an ordinary
      # member like any other; it just happens to resolve to dest's own
      # path. Only a member that ISN'T dest (the overwhelmingly common
      # shape - an archive listing individual named files/dirs rather
      # than ".") skips dest, because dest was simply never one of its
      # members to begin with - see the mongodb_exporter case below,
      # whose archive has no "./" entry at all.
      # The listing paths are ARCHIVE paths; with extra_opts:
      # --strip-components=N (robertdebock.phpmyadmin's own unpack) the
      # on-disk layout is dest/<stripped path>, so the member list must
      # go through the same stripping before becoming find start
      # arguments - verbatim archive paths point at directories that
      # don't exist on disk, failing every find with "No such file or
      # directory" (found live: the 0.9.1044 member-scoping fix kept
      # using raw archive paths and made phpmyadmin's unarchive task
      # fail outright where the pre-fix blanket walk had merely been
      # over-broad).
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

    # basic.py's set_owner_if_different/set_group_if_different resolve a
    # requested NAME before comparing it against the path's current
    # identity, and an unresolvable one is a plain fail_json(path=...,
    # msg='chown failed: failed to look up user <name>' / 'chgrp failed:
    # failed to look up group <name>') - note basic.py's own wording says
    # "user"/"group", never "owner"/"group". unarchive.py's main() walks
    # files_in_archive in listing order, so the path reported is the FIRST
    # member the pass reaches. That fail_json never receives res_args, so
    # the failure carries none of handler/dest/src/extract_results and no
    # changed of its own: the executor's default false is what a run
    # displays, even when the extraction before it did change the tree
    # (issue #2061, kpg 000015's chaos `group: '{{ ''{{ kpg_group }}'' }}'`,
    # whose doubly-templated value never resolves to a name).
    #
    # Each setter lstats its member first (user_and_group) and only then
    # resolves the name, so a listed member that is not on disk cannot die
    # in this lookup - real's own listing filtered it out, or the batched
    # pass below reports the stat as "Unexpected error when accessing
    # exploded file." the way real's OSError arm does.
    private def identity_lookup_failure(paths : Array(AttributePath)) : PluginResult?
      path = paths.find { |entry| File.info?(entry[:real], follow_symlinks: false) }
      return nil unless path

      message = nil
      if owner = file_attr_param("owner")
        message = owner_lookup_failure(owner)
      end
      if message.nil? && (group = file_attr_param("group"))
        message = group_lookup_failure(group)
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

    private def owner_lookup_failure(owner : String) : String?
      resolve_owner_uid(owner)
      nil
    rescue ex : OwnerLookupFailure
      ex.message
    end

    private def group_lookup_failure(group : String) : String?
      resolve_group_gid(group)
      nil
    rescue ex : OwnerLookupFailure
      ex.message
    end

    # The member real's attribute pass would die on, when the batched
    # chown/chgrp/chmod has already died the same way. unarchive.py's
    # main() walks handler.files_in_archive in order, passing each
    # `os.path.join(b_dest, filename)` to set_fs_attributes_if_different,
    # whose os.lstat raises straight into main()'s
    # "Unexpected error when accessing exploded file." fail_json - so the
    # reported path is the FIRST member, in archive order, that cannot be
    # stat'ed, never the first of whichever attribute was probed.
    #
    # That failure is self-inflicted in the ordinary case: real chmods
    # each directory member as it reaches it, so a task mode without the
    # search bit (`mode: u=rw,g=r,o=r`, wso2db's wso2am pack) makes that
    # member's own children unreachable for every later member - the
    # batch here fails on exactly the same members, because chmod visits
    # `find`'s start arguments in the same order and hits the same
    # unreachable ones. Each tool it drives reports an unreachable path
    # as "chmod: cannot access '<path>': <strerror>" / "find: '<path>':
    # <strerror>" (its own lstat failing - distinct from
    # "changing permissions of", the apply itself failing, which keeps
    # the per-attribute failure text), and the strerror in words maps
    # back to the errno basic.py prints, the same problem chcon's
    # selinux_tool_error solves. The lowest member index any such line
    # names is therefore real's failing member. Anything unparseable
    # returns nil and keeps the previous per-attribute failure handling.
    private def exploded_from_stderr(stderr : String, chunk : Array(AttributePath)) : {String, Int32}?
      index : Int32? = nil
      path : String? = nil
      errno : Errno? = nil
      stderr.each_line do |line|
        core = line.rpartition(": ")[0]
        next unless core.includes?("cannot access") || core.starts_with?("find: ")
        entry_index = chunk.index do |entry|
          core.ends_with?("'#{entry[:raw]}'") || core.ends_with?("‘#{entry[:raw]}’")
        end
        next unless entry_index
        next if index && index <= entry_index
        text = line.rpartition(": ")[2]
        candidate = Errno.values.find { |candidate_errno| candidate_errno.message == text } || next
        index = entry_index
        path = chunk[entry_index][:real]
        errno = candidate
      end
      return nil unless path && errno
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
      # -h: chown/chgrp default to dereferencing symlinks, which would
      # let an archive's symlink member redirect the ownership change
      # onto any file it points at (outside dest) - Ansible's
      # set_owner_if_different / set_group_if_different always use
      # os.lchown, never the dereferencing form.
      #
      # The probe first tests each path's lstat uid/gid - the exact
      # comparison set_owner/group_if_different makes - so `changed`
      # is only flagged for paths that genuinely differ and the
      # chown/chgrp is skipped entirely on an already-conforming tree.
      probe = remote_exec("#{find_prefix} #{member_args} #{probe_flag} #{shell_single_quote(value)}")
      apply_cmd = "#{find_prefix} #{member_args} -exec #{verb} -h #{shell_single_quote(value)} {} +"
      if probe[:exit_code] != 0
        # find itself failed (e.g. an owner name that resolves to
        # no user errors the probe before any path is visited) -
        # fall through to the blind apply, whose failure surfaces
        # exactly as it always did.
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
      elsif !probe[:stdout].strip.empty?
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
      index : Int32? = nil
      path : String? = nil
      errno : Errno? = nil
      stderr.each_line do |line|
        core = line.rpartition(": ")[0]
        next unless core.includes?("changing ownership of") || core.includes?("changing group of")
        entry_index = chunk.index do |entry|
          core.ends_with?("'#{entry[:raw]}'") || core.ends_with?("‘#{entry[:raw]}’")
        end
        next unless entry_index
        next if index && index <= entry_index
        text = line.rpartition(": ")[2]
        candidate = Errno.values.find { |candidate_errno| candidate_errno.message == text } || next
        index = entry_index
        path = chunk[entry_index][:real]
        errno = candidate
      end
      return nil unless path && errno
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

    private def apply_mode_on_chunk(member_args : String, find_prefix : String, dest : String, chunk : Array(AttributePath)) : NamedTuple(error: PluginResult?, changed: Bool, exploded: {String, Int32}?) # ameba:disable Metrics/CyclomaticComplexity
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
      # symlink member must be SKIPPED entirely - chmodding through
      # it would change the mode of whatever file the archive points
      # the link at, anywhere on the filesystem. Ansible's
      # set_mode_if_different on a symlink chmods through the link
      # and then restores the underlying mode (net effect: the
      # target's mode is unchanged); never touching it reaches the
      # same end state without the transient write - and the
      # re-lstat after that restore also means a symlink member can
      # never flip `changed` in real, which the probe's own
      # ! -type l mirrors.
      #
      # The ! -perm probe only runs for a pure-octal mode, where it
      # is exactly set_mode_if_different's prev_mode != requested
      # comparison. A symbolic mode string resolves against EACH
      # path's own current mode in real
      # (_symbolic_mode_to_octal(path_stat, mode)), which no single
      # find probe can express - those keep the blind apply with no
      # change detection (tar sets modes itself at extraction, so a
      # failed run leaves modes applied and only ownership ever
      # needs this flip in practice).
      if mode.matches?(/\A[0-7]+\z/)
        probe = remote_exec("#{find_prefix} #{member_args} ! -type l ! -perm #{shell_single_quote(mode)}")
        apply_cmd = "#{find_prefix} #{member_args} ! -type l -exec chmod #{shell_single_quote(mode)} {} +"
        if probe[:exit_code] != 0
          result = remote_exec(apply_cmd)
          if result[:exit_code] != 0
            if exploded = exploded_from_stderr(result[:stderr], chunk)
              return {error: nil, changed: true, exploded: exploded}
            end
            return {error: attribute_failure(dest, "mode", result), changed: true, exploded: nil}
          end
          {error: nil, changed: true, exploded: nil}
        elsif !probe[:stdout].strip.empty?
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
