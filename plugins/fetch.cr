#!/usr/bin/env crystal

require "json"
require "digest/sha1"
require "../src/krikri/base_plugin"

module Krikri
  # fetch plugin (ansible.builtin.fetch) - pulls a file from the target to
  # the controller, the inverse of copy. Always dispatched to run on the
  # controller (see PluginManager::CONTROLLER_ONLY_PLUGINS) so
  # BasePlugin#remote_download can actually SSH-pull from a genuinely
  # remote target; a local connection is a plain write-through-open copy,
  # the way the local connection's shutil.copyfile is.
  #
  # Ansible's fetch documents full check-mode support, but actually
  # skips outright under --check with "check mode not (yet) supported for
  # this module" (verified against a ansible-playbook --check run,
  # not the docs) - reused verbatim here.
  class FetchPlugin < BasePlugin
    # Ansible's fetch ACTION plugin does the whole transfer itself and only
    # ever executes slurp/copy behind the scenes, so the fetch MODULE's
    # own `type: bool` argument spec (flat, fail_on_missing,
    # validate_checksum) never runs and none of those three options can
    # fail a task on a bad spelling - the action plugin reads all of them
    # through boolean(value, strict=False) (fetch.py:45-48), which returns
    # False for any spelling outside convert_bool's true list (checked
    # against 2.21.6: `flat: notabool` takes the non-flat layout and
    # `fail_on_missing: notabool` ignores a missing source).

    def execute : PluginResult
      src = @params["src"]?
      dest = @params["dest"]?
      if result = action_preflight_result(src, dest)
        return result
      end
      src = remote_expand_user(src.as(String))

      # stat + slurp happen before any destination work in real fetch
      # (fetch.py:66-137), so a bad SOURCE is reported even when dest is
      # unusable.
      probe = source_probe(src)
      if failure = probe[:result]
        return failure
      end
      remote_checksum = probe[:checksum]

      dest_check = resolve_dest_path(dest.as(String), src)
      if failure = dest_check[:error]
        return action_fail_result(failure)
      end
      dest_path = dest_check[:path] || raise("resolve_dest_path returned no path and no error")

      existing = dest_checksum(dest_path)
      if failure = existing[:result]
        return failure
      end
      local_checksum = existing[:checksum]
      if local_checksum && local_checksum == remote_checksum
        return unchanged_result(dest_path, remote_checksum, src)
      end

      write_and_verify(dest_path, src, remote_checksum)
    end

    # Real fetch hashes what it just WROTE (fetch.py:185-192) and only
    # then applies validate_checksum; `checksum` is therefore the local
    # file's digest, not the remote one, which only shows up when a
    # transfer did not reproduce the source (a /dev/null symlink dest).
    private def write_and_verify(dest_path : String, src : String, remote_checksum : String) : PluginResult
      if result = ensure_dest_dir(dest_path)
        return result
      end
      if failure = transfer(src, dest_path)
        return failure
      end
      written = dest_checksum(dest_path)
      if failure = written[:result]
        return failure
      end
      new_checksum = written[:checksum] || ""
      new_md5 = native_checksum(dest_path, "md5")
      if lenient_bool(@params["validate_checksum"]?, default: true) && new_checksum != remote_checksum
        return checksum_mismatch_result(dest_path, src, new_checksum, new_md5, remote_checksum)
      end
      success_result(dest_path, src, new_checksum, new_md5, remote_checksum)
    end

    # Ansible's boolean(value, strict=False) for the three options its action
    # plugin reads (see the class comment): only the BOOLEANS spellings
    # (and the native true/1/1.0) decide, anything else is FALSE (the
    # argspec default is different, so the caller passes it explicitly),
    # and a missing option keeps the argspec's own default.
    private def lenient_bool(value : String?, default : Bool = false) : Bool
      return default unless value
      Krikri.lenient_boolean_true?(value)
    end

    # Real fetch's action-plugin failure order (fetch.py:44-64): the
    # check-mode skip first, then the two isinstance checks (plain `if`s -
    # dest's message OVERWRITES src's), then the presence check LAST
    # overwrites both, and the single AnsibleActionFail carries whatever
    # survived. The old module-level "missing required argument:
    # src/dest" results were never Ansible's shape - the action plugin fails
    # before the module ever validates anything (live-verified vs
    # 2.19.11). Ansible's presence check is a None check: an explicitly null
    # param counts as absent, an empty string does not. krikri's own
    # unsafe-dest-hostname guard stays ahead of it - it protects krikri's
    # own dest handling and Ansible has no equivalent failure.
    private def action_preflight_result(src : String?, dest : String?) : PluginResult?
      return check_mode_result if true?(@params["_ansible_check_mode"]?)
      return unsafe_host_result(src ? src : "") if !lenient_bool(@params["flat"]?) && unsafe_host_dir_name?(dest_host_name)
      msg = nil
      msg = "Invalid type supplied for source option, it must be a string" if non_string_param("src")
      msg = "Invalid type supplied for dest option, it must be a string" if non_string_param("dest")
      # BasePlugin demotes a null wire param to "" and records it here, so
      # presence is this plugin's own None answer - the shared wording and
      # ordering decision stays Krikri.action_required_src_dest_message's.
      if msg_present = Krikri.action_required_src_dest_message("ansible.builtin.fetch",
           src_present: !src.nil? && !explicit_null_param?("src"),
           dest_present: !dest.nil? && !explicit_null_param?("dest"))
        msg = msg_present
      end
      return action_fail_result(msg) if msg
      nil
    end

    # Real fetch's `dest is an existing directory...` / `calculated dest
    # ...` failures are `raise AnsibleActionFail(...)` inside the action
    # plugin (fetch.py:145-155): the executor catches the raised error, so
    # the registered result is the bare {failed, msg} shape (changed/
    # exception come from the controller backfills) and the [ERROR] block
    # is a single collapsed "Task failed: <msg>" with no middle segment.
    private def action_fail_result(msg : String) : PluginResult
      PluginResult.new(
        changed: false, failed: true,
        msg: msg,
        _ansible_action_level: true,
      )
    end

    private def unsafe_host_result(src : String) : PluginResult
      PluginResult.new(
        changed: false, failed: true,
        msg: "inventory hostname '#{dest_host_name}' cannot be used as a fetch destination directory (path separators or '..' would escape dest)",
        file: src,
      )
    end

    # Ansible's non-flat layout is dest/<task_vars['inventory_hostname']>/
    # <src> (fetch.py:159-163), and inventory_hostname keeps naming the
    # PLAY's host under `delegate_to:` - the delegate's own name never
    # enters the path, even though the file is read from it. @host.name is
    # the delegate here, so the origin host's inventory_hostname has to
    # come from the task vars instead (issue #1502: fetch delegated to
    # target2 was written under dest/target2/ where ansible wrote
    # dest/target/).
    private def dest_host_name : String
      @vars["inventory_hostname"]?.try(&.as_s?) || @host.name
    end

    private def check_mode_result : PluginResult
      # Ansible's registered fetch check-mode result runs skipped, msg,
      # changed - and carries NO failed key (live-verified vs 2.19.11
      # via `{{ r | to_json }}`).
      PluginResult.new(changed: false, failed: false, msg: "check mode not (yet) supported for this module", skipped: true,
        key_order: ["skipped", "msg", "changed"])
    end

    # real fetch expands a leading `~` through the connection's shell
    # before stat (fetch.py:56-57, action/__init__.py's
    # _remote_expand_user): a bare `~` becomes the REMOTE USER's home
    # (`echo ~<user>`, not $HOME - the local connection's default user is
    # the invoking login), and `~user` is passed through unchanged. A
    # shell rather than a passwd lookup is what real does, and the two
    # differ for a HOME that does not name the login user.
    private def remote_expand_user(path : String) : String
      return path unless path.starts_with?('~')
      head, _, rest = path.partition('/')
      expand = head == "~" ? "~#{remote_user_name}" : head
      # Real shell-quotes a name outside its user-home-path pattern, which
      # makes `echo` print it literally; leaving the path unexpanded has
      # the same effect on the stat that follows.
      return path unless expand.matches?(/\A~[A-Za-z0-9_.\-]*\z/)
      expanded = remote_exec("echo #{expand}", force_shell: true)[:stdout].lines.last?.try(&.strip)
      return path if expanded.nil? || expanded.empty? || expanded.includes?("..")
      rest.empty? ? expanded : File.join(expanded, rest)
    end

    # play_context.remote_user's default - Python's getpass.getuser(),
    # which checks LOGNAME/USER before the passwd entry.
    private def remote_user_name : String
      user = effective_connection.user.strip
      return user unless user.empty?
      ENV["LOGNAME"]? || ENV["USER"]? || System::User.find_by?(id: LibC.getuid.to_s).try(&.username) || ""
    end

    # Real fetch's stat leg, then its slurp leg (fetch.py:70-137). stat only
    # produces a checksum for an existing, READABLE regular file; every
    # other state leaves remote_checksum in (None, '1', '') and fetch
    # falls through to slurp, whose open() supplies the errno text.
    private def source_probe(src : String) : {result: PluginResult?, checksum: String}
      local_connection? ? local_source_probe(src) : remote_source_probe(src)
    end

    private def local_source_probe(src : String) : {result: PluginResult?, checksum: String}
      # stat.py's own follow=True os.stat: only ENOENT is a successful
      # "exists: false", every other errno fails the module.
      stat = native_stat_ex(src, follow: true)
      if stat.is_a?(Errno)
        return {result: stat_failure_result(src, stat), checksum: ""} unless stat == Errno::ENOENT
        return {result: source_read_failure_result(src, stat), checksum: ""}
      end
      return {result: directory_src_result(src), checksum: ""} if stat["isdir"]?.try(&.as_bool?)
      if stat["isreg"]?.try(&.as_bool?) && File.readable?(src)
        return {result: nil, checksum: native_checksum(src, "sha1")}
      end
      # An unreadable or non-regular path: slurp opens and reads it, and
      # either hashes the bytes or reports its open() errno.
      begin
        {result: nil, checksum: Digest::SHA1.hexdigest(File.read(src))}
      rescue e : File::Error
        {result: source_read_failure_result(src, e.os_error.as?(Errno) || Errno::EIO), checksum: ""}
      end
    end

    # The genuinely remote arm: there is no local filesystem access to the
    # source yet, so the same stat/read split runs through the connection.
    private def remote_source_probe(src : String) : {result: PluginResult?, checksum: String}
      return {result: directory_src_result(src), checksum: ""} if remote_dir_exists?(src)
      unless remote_file_exists?(src)
        return {result: source_read_failure_result(src, Errno::ENOENT), checksum: ""}
      end
      result = remote_exec("sha1sum #{shell_single_quote(src)}")
      if result[:exit_code] == 0
        {result: nil, checksum: result[:stdout].split.first? || ""}
      else
        errno = result[:stderr].includes?("Permission denied") ? Errno::EACCES : Errno::EIO
        {result: source_read_failure_result(src, errno), checksum: ""}
      end
    end

    # slurp.py's own open() failures (slurp.py:130-139), which fetch keeps
    # as its msg (only a not-found / directory one gets rewritten below).
    # The module API hands the exception along, so the [ERROR] block gets
    # "<msg>: [Errno n] <strerror>: '<path>'" while the registered msg
    # stays bare.
    private def source_read_failure_result(src : String, errno : Errno) : PluginResult
      bare = case errno.value
             when Errno::ENOENT.value then "File not found: #{src}"
             when Errno::EACCES.value then "File is not readable: #{src}"
             when Errno::EISDIR.value then "Source is a directory and must be a file: #{src}"
             else                          "Unable to slurp file: {source}"
             end
      fail_on_missing = lenient_bool(@params["fail_on_missing"]?, default: true)
      unless fail_on_missing
        # The not-fail_on_missing branch only sets `file`/`changed`; the
        # generic/directory msg rewrites below still run, every other
        # slurp failure registers no msg at all (fetch.py:105-124).
        rewritten = rewritten_slurp_message(bare)
        return PluginResult.new(changed: false, failed: false,
          msg: rewritten == bare ? "" : rewritten, file: src)
      end
      PluginResult.new(
        changed: false, failed: true,
        msg: rewritten_slurp_message(bare),
        _ansible_error_detail: "#{bare.rstrip(". ")}: [Errno #{errno.value}] #{errno.message}: '#{src}'",
      )
    end

    private def rewritten_slurp_message(bare : String) : String
      if bare.starts_with?("File not found")
        "the remote file does not exist, not transferring, ignored"
      elsif bare.downcase.starts_with?("source is a directory")
        "remote file is a directory, fetch cannot work on directories"
      else
        bare
      end
    end

    # fetch.py:85-104's stat-failure branch, whose AnsibleError text
    # already names the stat module's own strerror.
    private def stat_failure_result(src : String, errno : Errno) : PluginResult
      detail = "Failed to get information on remote file (#{src}): #{errno.message}"
      fail_on_missing = lenient_bool(@params["fail_on_missing"]?, default: true)
      unless fail_on_missing
        return PluginResult.new(changed: false, failed: false, msg: "#{detail}, ignored", file: src)
      end
      PluginResult.new(
        changed: false, failed: true,
        msg: detail, file: src,
        _ansible_action_failed_result: true,
      )
    end

    private def directory_src_result(src : String) : PluginResult
      msg = "remote file is a directory, fetch cannot work on directories"
      unless lenient_bool(@params["fail_on_missing"]?, default: true)
        return PluginResult.new(changed: false, failed: false, msg: "#{msg}, not transferring, ignored")
      end
      PluginResult.new(changed: false, failed: true, msg: msg,
        _ansible_action_failed_result: true)
    end

    # Real fetch's results carry NO msg key on either the success or the
    # already-present path (live-verified vs 2.21.6 at -v).
    private def unchanged_result(dest_path : String, remote_checksum : String, src : String) : PluginResult
      # Ansible's registered already-present result: changed, md5sum, file,
      # dest, checksum (live-verified vs 2.21.6).
      PluginResult.new(changed: false, failed: false, checksum: remote_checksum, md5sum: native_checksum(dest_path, "md5"), dest: dest_path, file: src,
        key_order: ["changed", "md5sum", "file", "dest", "checksum"])
    end

    private def success_result(dest_path : String, src : String, new_checksum : String, new_md5 : String,
                               remote_checksum : String) : PluginResult
      # Ansible's registered changed result: changed, md5sum, file, dest,
      # remote_md5sum, checksum, remote_checksum. 2.21.6 added `file` to
      # this dict (2.19.11 did not), and `checksum` is the LOCAL digest
      # written back, not a copy of remote_checksum (live-verified vs
      # 2.21.6).
      PluginResult.new(
        changed: true, failed: false,
        dest: dest_path, checksum: new_checksum,
        md5sum: new_md5,
        file: src,
        remote_checksum: remote_checksum, remote_md5sum: nil,
        key_order: ["changed", "md5sum", "file", "dest", "remote_md5sum", "checksum", "remote_checksum"]
      )
    end

    # fetch.py:191-195's post-transfer validation failure: a returned
    # (not raised) failed action result, whose block real renders with the
    # "Action failed." middle segment.
    private def checksum_mismatch_result(dest_path : String, src : String, new_checksum : String,
                                         new_md5 : String, remote_checksum : String) : PluginResult
      PluginResult.new(
        changed: false, failed: true, msg: "checksum mismatch",
        md5sum: new_md5, file: src, dest: dest_path, remote_md5sum: nil,
        checksum: new_checksum, remote_checksum: remote_checksum,
        _ansible_action_failed_result: true,
        key_order: ["changed", "failed", "msg", "md5sum", "file", "dest", "remote_md5sum", "checksum", "remote_checksum"]
      )
    end

    # Real fetch's local transfer is shutil.copyfile: a plain open(dest,
    # 'wb') over the source bytes, so the dest keeps ITS OWN mode (a new
    # one is 0666 & ~umask) and a special file such as a /dev/null symlink
    # works. FileUtils.cp additionally copies the source's mode, which
    # cannot even be chmod'd back on such a dest.
    private def transfer(src : String, dest_path : String) : PluginResult?
      unless local_connection?
        # scp's own creation/mode semantics for a genuinely remote source:
        # pre-create a missing dest at open()'s 0666 & ~umask and restore
        # the dest's prior mode after the transfer.
        unless File.exists?(dest_path)
          File.open(dest_path, "w", 0o666) { }
        end
        prior_mode = File.info(dest_path).permissions
        remote_download(src, dest_path)
        if File.info(dest_path).permissions != prior_mode
          File.chmod(dest_path, prior_mode)
        end
        return nil
      end
      File.open(src, "r") do |input|
        File.open(dest_path, "w", 0o666) do |output|
          IO.copy(input, output)
        end
      end
      nil
    rescue e : File::Error
      # local.py's put_file wraps shutil.copyfile's OSError in an
      # AnsibleError that escapes the action plugin's run(): the registered
      # msg carries "Task failed: Failed to transfer file to '<dest>'."
      # plus the OSError's own bytes-path text (live-verified vs 2.21.6).
      errno = e.os_error.as?(Errno) || Errno::EIO
      detail = "Failed to transfer file to '#{dest_path}': [Errno #{errno.value}] #{errno.message}: b'#{dest_path}'"
      PluginResult.new(
        changed: false, failed: true,
        msg: "Task failed: #{detail}",
        _ansible_error_detail: detail,
        _ansible_action_level: true,
      )
    end

    # ansible.utils.hashing.checksum: nil for a missing path or a
    # directory, the file's sha1 otherwise - and an AnsibleError when the
    # file exists but cannot be read, which real raises out of run()
    # uncaught (a bare "Task failed: Error while accessing the file
    # '<path>': [Errno ...]" block with no `file` key, live-verified vs
    # 2.21.6).
    private def dest_checksum(dest_path : String) : {result: PluginResult?, checksum: String?}
      return {result: nil, checksum: nil} unless File.exists?(dest_path)
      return {result: nil, checksum: nil} if File.directory?(dest_path)
      {result: nil, checksum: native_checksum(dest_path, "sha1")}
    rescue e : File::Error
      errno = e.os_error.as?(Errno) || Errno::EIO
      detail = "Error while accessing the file '#{dest_path}': [Errno #{errno.value}] #{errno.message}: '#{dest_path}'"
      {result: PluginResult.new(
        changed: false, failed: true,
        msg: "Task failed: #{detail}",
        _ansible_error_detail: detail,
        _ansible_action_level: true,
      ), checksum: nil}
    end

    private def ensure_dest_dir(dest_path : String) : PluginResult?
      dest_dir = File.dirname(dest_path)
      return nil if Dir.exists?(dest_dir)
      begin
        Dir.mkdir_p(dest_dir)
        nil
      rescue e : File::Error
        # Real fetch's dest-dir creation runs on the CONTROLLER
        # (makedirs_safe inside the action plugin's run()) - the
        # AnsibleError escapes run() uncaught, so the registered msg
        # carries the "Task failed: " prefix itself and there is no
        # `file` key (live-verified vs 2.21.6).
        failing, errno = python_makedirs_failure(dest_dir, e)
        detail = "Unable to create local directories '#{dest_dir}': [Errno #{errno.value}] #{errno.message}: b'#{failing}'"
        PluginResult.new(
          changed: false, failed: true,
          msg: "Task failed: #{detail}",
          # The block itself is the bare AnsibleError text; the registered
          # msg keeps the executor's "Task failed: " prefix.
          _ansible_error_detail: detail,
          _ansible_action_level: true,
        )
      end
    end

    # CPython's os.makedirs(exist_ok=True) reports the FIRST path it tried
    # to mkdir - the deepest missing component under the deepest existing
    # ancestor - not the top directory Crystal's mkdir_p names.
    private def python_makedirs_failure(path : String, ex : File::Error) : {String, Errno}
      existing = path
      while existing != "/" && !File.exists?(existing)
        existing = File.dirname(existing)
      end
      remainder = existing == "/" ? path.lchop('/') : path[(existing.size + 1)..]?
      failing = File.join(existing, remainder.to_s.split('/').first? || "")
      errno = if File.directory?(existing)
                ex.os_error.as?(Errno) || Errno::EACCES
              else
                Errno::ENOTDIR
              end
      {failing, errno}
    end

    # `flat: false` (the default) mirrors Ansible's own layout:
    # dest/<inventory_hostname>/<src, kept exactly as given, leading slash
    # and all>. `flat: true` writes straight to dest (or dest/<basename of
    # src> when dest ends with a path separator, same convention copy:
    # uses for a directory dest), after real's two isdir guards.
    #
    # Real fetch composes the destination and then applies
    # os.path.normpath before touching the filesystem, so the path is
    # normalized either way. The composition itself is plain string
    # concatenation that neither normalizes nor rejects '..', so a src
    # like "/../../etc/passwd" would resolve outside dest when the path
    # is opened. Upstream's own containment guard (is_subpath, added with
    # the CVE-2019-3828 fix) compares dest against original_dest while
    # the two are still the same string and can never fire (verified
    # against ansible-core 2.21: it normalizes and writes through the
    # escaped path), so this port enforces the containment upstream
    # intended: a composed destination that escapes dest fails with the
    # message from that guard instead of writing outside it.
    private def resolve_dest_path(dest_arg : String, src : String) : {path: String?, error: String?}
      flat = lenient_bool(@params["flat"]?)
      composed = if flat
                   # The isdir guards test the RAW dest argument, before
                   # tilde expansion or path_dwim (fetch.py:145-152).
                   if Dir.exists?(dest_arg) && !dest_arg.ends_with?(File::SEPARATOR)
                     return {path: nil, error: "dest is an existing directory, use a trailing slash if you want to fetch src into that directory"}
                   end
                   dest = expand_tilde(dest_arg)
                   if dest_arg.ends_with?(File::SEPARATOR)
                     dest = File.join(dest, File.basename(src))
                     if Dir.exists?(dest)
                       return {path: nil, error: "calculated dest '#{dest}' is an existing directory, use another path that does not point to an existing directory"}
                     end
                   end
                   dest
                 else
                   File.join(expand_tilde(dest_arg), dest_host_name, src)
                 end
      normalized = File.expand_path(composed)
      return {path: normalized, error: nil} if contained_in_dest?(dest_arg, normalized)
      {path: nil, error: "Detected directory traversal, expected to be contained in '#{dest_arg}' but got '#{composed}'"}
    end

    # Equivalent of ansible.utils.path.is_subpath on lexically normalized
    # absolute paths: child is contained when it equals the parent or
    # lives underneath it. dest has already been tilde-expanded by the
    # caller; File.expand_path also folds any '..' the dest itself
    # carries, so a dest that normalizes outside itself still bounds the
    # check at its real location.
    private def contained_in_dest?(dest : String, child : String) : Bool
      parent = File.expand_path(expand_tilde(dest))
      child == parent || child.starts_with?(parent.chomp(File::SEPARATOR) + File::SEPARATOR)
    end

    # `File.join` is plain string concatenation - it neither normalizes
    # nor rejects '..' - so a hostname containing '/' or '..' would write
    # outside the dest directory. Hostname comes from the playbook
    # author's own inventory, but an escaping destination is never
    # intended, so it's rejected outright.
    private def unsafe_host_dir_name?(name : String) : Bool
      name.empty? || name.includes?('/') || name.includes?('\\') || name.includes?('\0') || name == "." || name == ".."
    end
  end
end

input = STDIN.gets_to_end
config = JSON.parse(input)
plugin = Krikri::FetchPlugin.new(config)
plugin.run
