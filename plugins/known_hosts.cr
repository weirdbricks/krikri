#!/usr/bin/env crystal

# known_hosts module (ansible.builtin.known_hosts) - adds/removes a host
# key entry from an SSH known_hosts file, using the real `ssh-keygen`
# binary for lookup/removal (same approach Ansible's own module uses
# for the -F/-R side, though it also hand-parses the file itself - this
# implementation leans on ssh-keygen throughout, including for the
# present-with-matching-key idempotency check, since it already
# understands hashed (`hash_host: true`) entries without needing to
# replicate that hashing here). The hash_host itself is done the way
# the Ansible module does: hashing happens BEFORE the lookup/mutation (its
# hash_host_key replaces the hostname field with |1|<salt>|<HMAC-SHA1>
# before sanity_check/search_for_host_key run), never on the rest of the
# file; the echoed `key` in the result is the original param.
#
# Parameters:
#   name (required, alias host): hostname/IP the entry is for
#   key (required for state=present): full known_hosts-formatted key
#     line(s) (e.g. "example.com ssh-ed25519 AAAA...")
#   path (optional): known_hosts file (default ~/.ssh/known_hosts)
#   state (optional): "present" (default) or "absent"
#   hash_host (optional bool): hash the hostname portion once added

require "json"
require "base64"
require "../src/krikri/base_plugin"
require "../src/krikri/plugin_helpers/known_hosts_key"
require "../src/krikri/plugin_helpers/run_command_failure"

module Krikri
  class KnownHostsPlugin < BasePlugin
    # ansible.builtin.known_hosts's `type: bool` options, in the real argument-spec
    # declaration order (ansible-doc -j ansible.builtin.known_hosts). Validated at
    # module setup by BasePlugin#validate_bool_params! - see its block
    # comment for the real-Ansible semantics and message wording.
    protected def bool_params : Array(String)
      %w[hash_host]
    end

    # Registered-result key order (live-verified vs ansible-core 2.19.11 on
    # Ubuntu 22.04, round 992000 + local container replay): known_hosts.py's
    # main() does `results = copy.copy(module.params)` (echoing every param)
    # and `results.update(enforce_state(...))` (changed, then diff), then
    # AnsibleModule._return_formatted's add_path_info appends the stat block
    # (uid, gid, owner, group, mode, size) and overwrites `state` with the
    # path's kind ("file") - the executor backfills failed last. The echo
    # order itself follows the same rule as authorized_key's: explicitly-
    # passed params alphabetically (the controller sorts the module-args
    # handoff), then the canonical name an alias supplied (when the task
    # spelled only `host:`), then not-passed params in argument-spec order
    # (path, hash_host, state) and the validator-appended key=None last -
    # the order AnsibleModule ends up with (live-verified vs 2.21.6 with
    # key-less, state-less and hash_host-explicit subsets).
    # The check-mode path exits INSIDE enforce_state with
    # exit_json(changed=, diff=) before the params echo ever merges, so it
    # registers [changed, diff, failed] with no echo keys and no stat block.
    KH_PARAM_DEFAULT_ORDER  = ["path", "hash_host", "state"]
    KH_STAT_ORDER           = ["uid", "gid", "owner", "group", "mode", "size"]
    KNOWN_HOSTS_CHECK_ORDER = ["changed", "diff"]

    private record HostKeySearch, found : Bool, replace_or_add : Bool, found_line : Int32?
    private record NormalizedKey, options : String?, host : String, type : String, key : String

    def execute : PluginResult
      validate_bool_params!
      name = effective_name
      return PluginResult.new(changed: false, failed: true, msg: "missing required arguments: name") unless name

      state = normalized_state
      return with_alias_warning(state) if state.is_a?(PluginResult)

      sshkeygen = resolved_sshkeygen
      return with_alias_warning(sshkeygen) if sshkeygen.is_a?(PluginResult)

      path = expanded_path
      # params["name"].lower() in real: the lookup, the hash_host digest,
      # the -R removal and the comma check all run on the lowercased name,
      # while the echoed `name` keeps the original spelling.
      host = name.downcase
      prepared = prepare_key(host)
      return with_alias_warning(prepared) if prepared.is_a?(PluginResult)
      key_param = prepared.param
      work_key = prepared.work_key

      if failure = pre_search_failure(state, key_param, work_key, host, sshkeygen)
        return with_alias_warning(failure)
      end

      search = search_for_host_key(host, path, work_key, sshkeygen)
      return with_alias_warning(search) if search.is_a?(PluginResult)

      diff = compute_diff(path, search.found_line, search.replace_or_add, state, work_key)

      if early = absent_key_mismatch_result(name, path, state, search, key_param, diff)
        return with_alias_warning(early)
      end

      if true?(@params["_ansible_check_mode"]?)
        changed = search.replace_or_add || (state == "present") != search.found
        return with_alias_warning(PluginResult.new(changed: changed, failed: false, diff: diff,
          key_order: KNOWN_HOSTS_CHECK_ORDER))
      end

      if failure = mutate(host, sshkeygen, path, search, state, work_key, key_param)
        return with_alias_warning(failure)
      end

      with_alias_warning(full_result(name, path, state, changed: mutation_changed?(search, state, key_param), diff: diff))
    end

    # enforce_state resolves the binary BEFORE its "No key specified"
    # check, so a host without ssh-keygen fails every known_hosts task with
    # get_bin_path's message - even a state=absent no-op.
    private def resolved_sshkeygen : String | PluginResult
      found, searched = PluginHelpers::GetBinPath.find(
        ->(cmd : String) { remote_exec(cmd) }, "ssh-keygen")
      return found if found
      PluginResult.new(changed: false, failed: true,
        msg: PluginHelpers::GetBinPath.missing_executable_error("ssh-keygen", searched))
    end

    private record PreparedKey, param : String?, work_key : String?

    # Real's key handling: Python truthiness (only None/"" are falsy, a
    # whitespace-only key IS a key) and the hash_host crash an empty split
    # causes in hash_host_key.
    private def prepare_key(host : String) : PreparedKey | PluginResult
      raw_key = @params["key"]?
      key_param = raw_key.nil? || raw_key.empty? ? nil : raw_key
      if key_param && true?(@params["hash_host"]?) && key_param.strip.empty?
        return PluginResult.module_crash("list index out of range")
      end
      PreparedKey.new(key_param, working_key(host, key_param))
    end

    # Real: removing a key that doesn't match any entry returns early with
    # no change (the full echo shape, not the bare check-mode one - main()'s
    # params echo still merges around this early return).
    private def absent_key_mismatch_result(name : String, path : String, state : String,
                                           search : HostKeySearch, key_param : String?,
                                           diff : JSON::Any) : PluginResult?
      return unless state == "absent" && search.found_line.nil? && key_param
      full_result(name, path, state, changed: false, diff: diff)
    end

    # AnsibleModule's alias handling: a present `host:` overwrites the
    # canonical `name:` (whatever the task also spelled there) and warns
    # when both were supplied. The engine forwards task args unmodified,
    # so the module side has to redo it (live-verified vs 2.21.6).
    private def effective_name : String?
      host = @params["host"]?
      return @params["name"]? unless host

      @alias_warning = "Both option name and its alias host are set." if @params.has_key?("name")
      host
    end

    @alias_warning : String?

    # module.warn() rides the result's warnings list (printed as a
    # [WARNING] line and registered), on success, fail_json failures and
    # the check-mode early exit alike.
    private def with_alias_warning(result : PluginResult) : PluginResult
      return result unless warning = @alias_warning

      existing = result.extra["warnings"]?.try(&.as_a?) || [] of JSON::Any
      result.extra["warnings"] = JSON::Any.new(existing + [JSON::Any.new(warning)])
      result
    end

    private def normalized_state : String | PluginResult
      state = @params["state"]?
      state = "present" if state.nil? || state.empty?
      unless {"present", "absent"}.includes?(state)
        return PluginResult.new(changed: false, failed: true, msg: "state must be 'present' or 'absent', got '#{state}'")
      end
      state
    end

    private def expanded_path : String
      raw_path = @params["path"]?
      # The default applies only when the option was NOT supplied: an
      # explicit `path: null`/`path: ""` reaches real as "" and it tries
      # to write that empty filename (a crash) instead of the default
      # file.
      raw_path = "~/.ssh/known_hosts" if raw_path.nil?
      # type: path is expanduser(expandvars(value)) in module_utils.
      expand_tilde(expand_dollar_vars(raw_path))
    end

    # Real order: hash_host hashing happens BEFORE the sanity check and
    # the search, and a trailing newline is guaranteed on the working
    # key. The echoed `key` stays the original param.
    private def working_key(host : String, key_param : String?) : String?
      return nil unless key_param

      key = true?(@params["hash_host"]?) ? PluginHelpers::KnownHostsKey.hash_host_line(host, key_param.strip) : key_param
      key.ends_with?('\n') ? key : key + "\n"
    end

    private def pre_search_failure(state : String, key_param : String?, work_key : String?, host : String, sshkeygen : String) : PluginResult?
      # Real enforce_state: "No key specified when adding a host" fires
      # before the sanity check (plain fail_json - no param echo).
      unless key_param || state == "absent"
        return PluginResult.new(changed: false, failed: true, msg: "No key specified when adding a host")
      end

      sanity_check(host, work_key, sshkeygen) if work_key
    end

    # Whether the executed mutation (whole-host ssh-keygen -R for a
    # key-less absent, or the line rewrite) changed the file - the same
    # conditions Ansible's enforce_state sets `results['changed']` under.
    private def mutation_changed?(search : HostKeySearch, state : String, key_param : String?) : Bool
      whole_host_removal = search.found && key_param.nil? && state == "absent"
      rewrite = search.replace_or_add || search.found != (state == "present")
      whole_host_removal || rewrite
    end

    # The executed mutation: Ansible only ever runs ssh-keygen -R when
    # removing a whole host WITHOUT a key; with a key it rewrites the
    # file, dropping just the matched line (and appending the key for
    # state=present). Returns a failure result or nil on success.
    private def mutate(host : String, sshkeygen : String, path : String, search : HostKeySearch, state : String, work_key : String?, key_param : String?) : PluginResult?
      if search.found && key_param.nil? && state == "absent"
        argv = [sshkeygen, "-R", host, "-f", path]
        result = remote_exec(argv.map { |arg| shell_quote(arg) }.join(' '))
        # run_command(check_rc=True)'s failure shape: cmd/rc/stdout/stderr
        # with msg=heuristic_log_sanitize(stderr.rstrip()) (live-verified on
        # a read-only directory: ssh-keygen's own "mkstemp: Permission
        # denied", rc 255).
        unless result[:exit_code] == 0
          return PluginHelpers::RunCommandFailure.nonzero_exit(
            PluginHelpers::RunCommandFailure.clean_args(argv),
            result[:exit_code], result[:stdout], result[:stderr])
        end
      end

      if search.replace_or_add || search.found != (state == "present")
        return rewrite(path, search.found_line, search.replace_or_add, state, work_key)
      end

      nil
    end

    # The non-check-mode registered shape: the echoed params (key may be
    # JSON null when state=absent was given without one), changed, diff,
    # then - because the result carries an existing `path` - add_path_info's
    # stat block, with `state` overwritten to the path's kind.
    private def full_result(name : String, path : String, state : String, changed : Bool, diff : JSON::Any) : PluginResult
      result = PluginResult.new(changed: changed, failed: false, diff: diff, key_order: result_key_order)
      if raw_key = @params["key"]?
        # An explicit `key: null` echoes null, not the demoted "" the
        # engine's wire parser hands plugins.
        result.extra["key"] = explicit_null_param?("key") ? JSON::Any.new(nil) : JSON::Any.new(raw_key)
      else
        result.extra["key"] = JSON::Any.new(nil)
      end
      # The alias spelling stays in the params echo next to the canonical
      # name (AnsibleModule._handle_aliases leaves it there).
      if host_param = @params["host"]?
        result.extra["host"] = explicit_null_param?("host") ? JSON::Any.new(nil) : JSON::Any.new(host_param)
      end
      result.extra["name"] = JSON::Any.new(name)
      result.extra["path"] = JSON::Any.new(path)
      result.extra["hash_host"] = JSON::Any.new(true?(@params["hash_host"]?))
      if stat = path_stat(path)
        result.extra["uid"] = JSON::Any.new(stat[:uid])
        result.extra["gid"] = JSON::Any.new(stat[:gid])
        result.extra["owner"] = JSON::Any.new(stat[:owner])
        result.extra["group"] = JSON::Any.new(stat[:group])
        result.extra["mode"] = JSON::Any.new(stat[:mode])
        result.extra["size"] = JSON::Any.new(stat[:size])
        result.extra["state"] = JSON::Any.new(stat[:kind])
      else
        result.extra["state"] = JSON::Any.new(state)
      end
      result
    end

    private def result_key_order : Array(String)
      given = @params.keys.select { |key| !key.starts_with?("_ansible_") }.sort!
      # Real's params order: supplied args alphabetically, then the
      # canonical name an alias supplied (when the task spelled only
      # `host:`), then defaulted options in argument-spec order, then the
      # validator's key=None.
      given << "name" unless given.includes?("name")
      order = given.dup
      KH_PARAM_DEFAULT_ORDER.each do |key|
        order << key unless given.includes?(key)
      end
      order << "key" unless given.includes?("key")
      order + ["changed", "diff"] + KH_STAT_ORDER
    end

    # add_path_info's stat block: uid/gid as ints, owner/group as names,
    # mode as Ansible's '0%03o' octal string, size as int, and the path kind
    # ('link' / 'directory' / 'hard' / 'file') that overwrites the echoed
    # state param. nil when the path doesn't exist (no stat keys at all,
    # state stays the original param).
    private def path_stat(path : String) : NamedTuple(uid: Int64, gid: Int64, owner: String, group: String, mode: String, size: Int64, kind: String)?
      result = remote_exec("stat -c '%u|%g|%U|%G|%s|%a|%h|%F' -- #{shell_quote(path)}")
      return nil unless result[:exit_code] == 0

      parts = result[:stdout].strip.split("|")
      return nil unless parts.size == 8

      uid = parts[0].to_i64?
      gid = parts[1].to_i64?
      size = parts[4].to_i64?
      nlink = parts[6].to_i64?
      return nil unless uid && gid && size && nlink

      kind = if parts[7].starts_with?("symbolic link")
               "link"
             elsif parts[7].starts_with?("directory")
               "directory"
             elsif nlink > 1
               "hard"
             else
               "file"
             end

      {
        uid:   uid,
        gid:   gid,
        owner: parts[2],
        group: parts[3],
        mode:  "0" + parts[5].rjust(3, '0'),
        size:  size,
        kind:  kind,
      }
    end

    # known_hosts.py sanity_check(): whenever a key is supplied, let
    # ssh-keygen -F look the host up in a temp file holding just that key -
    # a garbage key (or one whose host field does not match) finds nothing.
    private def sanity_check(host : String, key : String, sshkeygen : String) : PluginResult?
      if host =~ /\S+(\s+)?,(\s+)?/
        return PluginResult.new(changed: false, failed: true,
          msg: "Comma separated list of names is not supported. Please pass a single name to lookup in the known_hosts file.")
      end

      tmp = "/tmp/krikri_known_hosts_#{Random::Secure.hex(6)}"
      remote_exec("printf '%s' #{shell_quote(key)} > #{shell_quote(tmp)}")
      lookup = remote_exec("#{shell_quote(sshkeygen)} -F #{shell_quote(host)} -f #{shell_quote(tmp)}")
      remote_exec("rm -f #{shell_quote(tmp)}")
      return nil unless lookup[:stdout].empty?

      # 2.21's sanity_check failure now carries the ssh-keygen run's rc,
      # plus stderr when it produced any (2.19 emitted msg alone).
      result = PluginResult.new(changed: false, failed: true, msg: "Host parameter does not match hashed host field in supplied key")
      result.extra["rc"] = JSON::Any.new(lookup[:exit_code].to_i64)
      stderr = lookup[:stderr].to_s.strip
      result.extra["stderr"] = JSON::Any.new(stderr) unless stderr.empty?
      result
    end

    # known_hosts.py search_for_host_key(): (found, replace_or_add,
    # found_line) from one ssh-keygen -F run over the file. found_line is
    # the 1-based line number of the same-key-type entry (parsed from the
    # "# Host ... found: line N" comment lines ssh-keygen prints).
    private def search_for_host_key(name : String, path : String, key : String?, sshkeygen : String) : HostKeySearch | PluginResult
      return HostKeySearch.new(false, false, nil) unless File.exists?(path)

      stdout = ssh_keygen_lookup(name, path, sshkeygen)
      return stdout if stdout.is_a?(PluginResult)
      # ssh-keygen found no entry at all (its rc 0/1-with-no-output
      # case): real returns (False, False, None) BEFORE its no-key
      # shortcut, so an absent-without-key host that isn't in the file is
      # a no-op rather than a whole-host -R/rewrite.
      return HostKeySearch.new(false, false, nil) if stdout.nil?

      # No key supplied: found, but never replace anything with it.
      return HostKeySearch.new(true, false, nil) unless key

      new_key = normalize_key(key)
      return HostKeySearch.new(true, true, nil) unless new_key

      found_line : Int32? = nil
      stdout.split('\n').each do |line|
        next if line.empty?

        if line.starts_with?('#')
          if match = line.match(/found: line (\d+)/)
            found_line = match[1].to_i
          end
          next
        end
        found_key = normalize_key(line)
        next unless found_key

        if classified = classify_match(new_key, found_key, found_line)
          return classified
        end
      end

      HostKeySearch.new(true, true, nil)
    end

    # The raw ssh-keygen -F stdout for *name* in *path*, or the failure
    # Ansible's module raises when ssh-keygen itself goes wrong. nil is
    # real's "host not found" case (rc 0 or 1 with no output at all).
    private def ssh_keygen_lookup(name : String, path : String, sshkeygen : String) : String? | PluginResult
      result = remote_exec("#{shell_quote(sshkeygen)} -F #{shell_quote(name)} -f #{shell_quote(path)}")
      if result[:stdout].empty? && result[:stderr].empty? && (result[:exit_code] == 0 || result[:exit_code] == 1)
        return nil
      end
      if result[:exit_code] != 0
        return PluginResult.new(changed: false, failed: true,
          msg: "ssh-keygen failed (rc=#{result[:exit_code]}, stdout='#{result[:stdout]}',stderr='#{result[:stderr]}')")
      end
      result[:stdout]
    end

    # Ansible's per-entry comparison: @cert-authority/@revoked entries only
    # ever match exactly; otherwise a hashed-vs-hashed host borrows the
    # found entry's host (the salts differ), an exact dict match is a
    # no-op, and a same-type mismatch means replace.
    private def classify_match(new_key : NormalizedKey, found_key : NormalizedKey, found_line : Int32?) : HostKeySearch?
      if opts = found_key.options
        if opts.starts_with?("@cert-authority") || opts.starts_with?("@revoked")
          return HostKeySearch.new(true, false, found_line) if new_key == found_key
          return nil
        end
      end

      host = new_key.host
      host = found_key.host if new_key.host.starts_with?("|1|") && found_key.host.starts_with?("|1|")
      effective = NormalizedKey.new(new_key.options, host, new_key.type, new_key.key)
      return HostKeySearch.new(true, false, found_line) if effective == found_key
      return HostKeySearch.new(true, true, found_line) if effective.type == found_key.type
      nil
    end

    # known_hosts.py normalize_known_hosts_key(): optional marker field,
    # then host, key type, blob - trailing comment information dropped.
    private def normalize_key(line : String) : NormalizedKey?
      parts = line.strip.split(/\s+/)
      return nil if parts.empty?

      if parts[0].starts_with?('@')
        return nil unless parts.size >= 4
        NormalizedKey.new(parts[0], parts[1], parts[2], parts[3])
      else
        return nil unless parts.size >= 3
        NormalizedKey.new(nil, parts[0], parts[1], parts[2])
      end
    end

    # known_hosts.py compute_diff(): before/after file content around the
    # planned mutation - computed BEFORE any mutation, so an unchanged
    # file yields before == after and a whole-host -R removal (which real
    # performs outside this function's line logic) still shows an
    # unmodified diff, exactly like real.
    private def compute_diff(path : String, found_line : Int32?, replace_or_add : Bool, state : String, key : String?) : JSON::Any
      before = ""
      before_header = path
      if File.exists?(path)
        begin
          before = read_known_hosts(path)
        rescue
          before = ""
        end
      else
        before_header = "/dev/null"
      end

      after = planned_lines(before, found_line, replace_or_add, state, key).join
      JSON.parse({
        "before_header" => before_header,
        "after_header"  => path,
        "before"        => before,
        "after"         => after,
      }.to_json)
    end

    # The line list Ansible's compute_diff (and, identically, its mutation
    # block) derives: drop the found_line-th line when removing/replacing,
    # append the (newline-terminated) key at the end for state=present.
    private def planned_lines(content : String, found_line : Int32?, replace_or_add : Bool, state : String, key : String?) : Array(String)
      lines = [] of String
      content.each_line(chomp: false) { |line| lines << line }

      if (replace_or_add || state == "absent") && found_line && found_line >= 1 && found_line <= lines.size
        lines.delete_at(found_line - 1)
      end
      if state == "present" && (replace_or_add || found_line.nil?) && key
        lines << key
      end
      lines
    end

    # The mutation real performs for keyed add/replace/remove: rewrite the
    # file (drop the matched line, append the key for state=present) via a
    # temp file in the same directory + rename. Attributes mirror Ansible's
    # atomic_move: an existing dest keeps its mode/owner, a newly created
    # file gets 0666 & ~umask. Returns a failure result (Ansible raises out
    # of enforce_state with "Failed to write to file '<path>'."), the crash
    # its own atomic_move raises for a bare relative path, or nil.
    private def rewrite(path : String, found_line : Int32?, replace_or_add : Bool, state : String, key : String?) : PluginResult?
      existed = File.exists?(path)
      content = ""
      if existed
        begin
          content = read_known_hosts(path)
        rescue ex : IO::Error
          # real's `except OSError: raise Exception("Failed to read
          # <path>.")` - the controller composes the outer message with
          # the OSError chain ("Failed to read '<path>': [Errno 21] Is a
          # directory: '<path>'").
          return PluginResult.module_crash(
            "Failed to read '#{path}': #{file_os_error_text(ex)}: '#{path}'")
        end
      end
      new_content = planned_lines(content, found_line, replace_or_add, state, key).join

      # tempfile.NamedTemporaryFile(dir=os.path.dirname(path)): Python's
      # prefix/random-alphabet name in posixpath.dirname ("" - the cwd -
      # for a bare relative path). A failed create/write is an OSError
      # chained under "Failed to write to file <path>.".
      tmp = python_tempfile_path(path)
      begin
        File.write(tmp, new_content)
      rescue ex : IO::Error
        return PluginResult.module_crash(
          "Failed to write to file '#{path}': #{file_os_error_text(ex, tmp)}")
      end

      begin
        copy_or_init_attributes(tmp, path) if existed
        File.chmod(tmp, 0o666 & ~creation_umask) unless existed
      rescue ex : File::Error
        # atomic_move's attribute copy raises the raw OSError (only EPERM
        # is tolerated, see #copy_or_init_attributes). The temp file stays
        # behind, as NamedTemporaryFile(delete=False) leaves it.
        return PluginResult.module_crash(file_os_error_text(ex, tmp))
      end

      begin
        File.rename(tmp, path)
      rescue ex : IO::Error
        # os.rename's OSError: real wraps non-workaround errnos as
        # "Could not replace <dest> with <src>." and the controller
        # appends the OSError's bytes-repr chain - this is the path an
        # explicit `path: ""` takes ([Errno 2], b'<tmp>' -> b'').
        return PluginResult.module_crash(
          "Could not replace #{PythonRepr.string(path)} with #{PythonRepr.string(tmp)}: #{file_os_error_text(ex, tmp, path, bytes_repr: true)}")
      end

      # known_hosts.py hands its written temp file to AnsibleModule#atomic_move,
      # which - only when the destination did not exist before the rename -
      # ends by stat'ing os.path.dirname(b_dest) for the directory's setgid
      # bit. A path with no directory component (the generator's `path: 37`)
      # has an EMPTY dirname, and that stat runs on bytes, so os.stat(b'')
      # raises out of atomic_move: real ansible fails the task with
      # "[Errno 2] No such file or directory: b''" and, because the rename
      # already happened, the file it just created stays behind
      # (live-verified vs ansible-core 2.21.6). File.dirname answers "."
      # where posixpath gives "", hence the raw-slash test.
      if !existed && !path.includes?('/')
        detail = "[Errno 2] No such file or directory: b''"
        return PluginResult.module_crash(detail)
      end
      nil
    end

    private def copy_or_init_attributes(tmp : String, path : String) : Nil
      stat = File.info(path)
      File.chmod(tmp, stat.permissions)
      begin
        File.chown(tmp, stat.owner_id.to_s.to_i, stat.group_id.to_s.to_i)
      rescue ex : File::Error
        # real tolerates EPERM only (non-root chown to the destination's
        # owner); every other errno propagates out of atomic_move.
        raise ex unless ex.os_error.try(&.value) == 1
      end
    end

    # Python's text-mode read of the file: universal newlines turn CRLF
    # and lone CR into LF before compute_diff/mutation see the content,
    # and the rewrite therefore writes LF (live-verified vs 2.21.6 - a
    # CRLF known_hosts file comes back LF-only).
    private def read_known_hosts(path : String) : String
      content = File.read(path)
      return content unless content.includes?('\r')
      content.gsub("\r\n", "\n").gsub('\r', '\n')
    end

    # posixpath.dirname: "" (not ".") when the path has no separator.
    private def python_dirname(path : String) : String
      index = path.rindex('/')
      return "" unless index
      return "/" if index == 0
      path[0...index]
    end

    # tempfile._RandomNameSequence's alphabet, so a failure message names a
    # temp file shaped like the one real's NamedTemporaryFile created.
    TMP_RANDOM_CHARS = "abcdefghijklmnopqrstuvwxyz0123456789_"

    private def python_tempfile_path(path : String) : String
      # tempfile._mkstemp_inner abspaths its dir first, so even a bare
      # relative path's temp file is named absolutely in a failure (the
      # controller only knows the temporary filename from that message).
      dir = python_dirname(path)
      dir = dir.empty? ? Dir.current : (dir.starts_with?('/') ? dir : File.join(Dir.current, dir))
      name = String.build(11) do |io|
        io << "tmp"
        8.times { io << TMP_RANDOM_CHARS[Random::Secure.rand(TMP_RANDOM_CHARS.size)] }
      end
      dir == "/" ? "/#{name}" : "#{dir}/#{name}"
    end

    # Python str(OSError): "[Errno N] <strerror>" plus the failing path's
    # repr - bytes repr (b'...') for atomic_move/rename, str for the
    # text-mode open.
    private def file_os_error_text(ex : IO::Error, path : String? = nil, path2 : String? = nil, bytes_repr : Bool = false) : String
      errno = ex.os_error
      base = errno.is_a?(Errno) ? "[Errno #{errno.value}] #{errno.message}" : (ex.message || "")
      return base unless path
      quoted = bytes_repr ? PluginHelpers::FileAttrs.python_bytes_repr(path) : PythonRepr.string(path)
      second = path2 ? " -> #{bytes_repr ? PluginHelpers::FileAttrs.python_bytes_repr(path2) : PythonRepr.string(path2)}" : ""
      "#{base}: #{quoted}#{second}"
    end

    private def shell_quote(str : String) : String
      "'" + str.gsub("'", "'\\''") + "'"
    end
  end
end

input = STDIN.gets_to_end
config = JSON.parse(input)
plugin = Krikri::KnownHostsPlugin.new(config)
plugin.run
