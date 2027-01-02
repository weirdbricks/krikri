#!/usr/bin/env crystal

require "json"
require "http/client"
require "uri"
require "openssl"
require "file_utils"
require "../src/krikri/base_plugin"
require "../src/krikri/plugin_helpers/authorized_keys_file"
require "../src/krikri/plugin_helpers/tls_backend"

module Krikri
  # Authorized_key plugin - manages a public key in a user's
  # ~/.ssh/authorized_keys file
  # Compatible with (a subset of) Ansible's ansible.posix.authorized_key module
  # (this one lives in the ansible.posix collection, not ansible-core)
  #
  # Parameters:
  #   user (required unless path: is given): whose authorized_keys file to edit
  #   key (required): the public key line (options + type + blob + comment)
  #   state (optional): present (default) or absent
  #   path (optional): explicit authorized_keys path, overriding the
  #     user's home-directory default (the user's NSS home + /.ssh/authorized_keys)
  #   manage_dir (optional, default yes): create ~/.ssh (mode 0700) if missing
  class AuthorizedKeyPlugin < BasePlugin
    # Registered key order of the echoed params dict: Ansible's module.params
    # dict starts from the CONTROLLER-SORTED task args (the module-args
    # handoff is serialized with sort_keys, so explicitly-passed params
    # echo alphabetically), then the not-passed params in a fixed order
    # (live-verified vs ansible.posix 2.2.2 / ansible-core 2.19.11 with
    # four different explicit-param subsets, incl. round 992000's
    # user+key+state probes: key, state, user, manage_dir, exclusive,
    # validate_certs, follow, path, key_options, comment). keyfile (the
    # resolved path) follows, then changed; the executor backfills failed
    # last. The stat block add_path_info appends (uid, gid, owner, group,
    # mode, size, with `state` overwritten to the file's kind) lands after
    # changed, exactly like real, since those keys are unlisted here.
    AK_PARAM_DEFAULT_ORDER = ["manage_dir", "state", "exclusive", "validate_certs",
                              "follow", "path", "key_options", "comment"]

    private def result_key_order : Array(String)
      given = @params.keys.select { |k| !k.starts_with?("_ansible_") }.sort!
      order = given.dup
      AK_PARAM_DEFAULT_ORDER.each do |key|
        order << key unless given.includes?(key)
      end
      # enforce_state assigns params['keyfile'] at its first (no-write)
      # keyfile() call, then params['diff'] inside the do_write branch,
      # then params['changed'] - so a diffing run registers the diff
      # between keyfile and changed (live-verified vs ansible.posix 2.2.2
      # / ansible-core 2.21.6).
      order << "keyfile" << "diff" << "changed"
      order
    end

    # The Ansible module's own VALID_SSH2_KEY_TYPES allowlist (ansible.posix
    # authorized_key's parsekey): a new-key line is valid iff one of its
    # whitespace-separated tokens is exactly one of these.
    VALID_SSH2_KEY_TYPES = [
      "sk-ecdsa-sha2-nistp256@openssh.com",
      "sk-ecdsa-sha2-nistp256-cert-v01@openssh.com",
      "webauthn-sk-ecdsa-sha2-nistp256@openssh.com",
      "ecdsa-sha2-nistp256",
      "ecdsa-sha2-nistp256-cert-v01@openssh.com",
      "ecdsa-sha2-nistp384",
      "ecdsa-sha2-nistp384-cert-v01@openssh.com",
      "ecdsa-sha2-nistp521",
      "ecdsa-sha2-nistp521-cert-v01@openssh.com",
      "sk-ssh-ed25519@openssh.com",
      "sk-ssh-ed25519-cert-v01@openssh.com",
      "ssh-ed25519",
      "ssh-ed25519-cert-v01@openssh.com",
      "ssh-dss",
      "ssh-rsa",
      "ssh-xmss@openssh.com",
      "ssh-xmss-cert-v01@openssh.com",
      "rsa-sha2-256",
      "rsa-sha2-512",
      "ssh-rsa-cert-v01@openssh.com",
      "rsa-sha2-256-cert-v01@openssh.com",
      "rsa-sha2-512-cert-v01@openssh.com",
      "ssh-dss-cert-v01@openssh.com",
    ]

    private record PreparedKey, key : String, path : String, key_lines : Array(String)

    private def prepare_key(key : String) : PluginResult | PreparedKey
      # Ansible has no early return for an empty key: it still resolves
      # keyfile (failing for an unknown user) and passes the empty key
      # list to enforce_state, where exclusive=true removes every entry
      # and reports changed. Short-circuiting here skipped all of that.
      #
      # Ansible module's looks_like_url/fetch_file: a key that is a URL
      # (http/https/ftp/file) is fetched first and the fetched body
      # becomes the key material - "invalid key specified: https://..."
      # never happens on Ansible (lucasmaurice.users, jtprogru.hosts).
      key = fetch_url_key(key)
      return PluginResult.new(changed: false, failed: true, msg: @fetch_error) if key.nil?

      # Ansible's keyfile() does a real pwd.getpwnam(user) and
      # hard-fails the task when the user isn't in the passwd DB - it
      # never guesses a home directory for a user that doesn't exist
      # (round 811277, jtprogru.profile: krikri silently invented
      # /home/jtprogru/.ssh/authorized_keys and "succeeded" where
      # ansible-playbook fails, live-verified).
      if failure = missing_user_result(true?(@params["_ansible_check_mode"]?))
        return failure
      end

      path = resolve_path
      return PluginResult.new(changed: false, failed: true, msg: "Could not determine authorized_keys path: provide 'path' or a valid 'user'") unless path

      # Ansible splits the key into lines, drops blank and
      # '#'-prefixed ones, and hard-fails the task on the FIRST line
      # without a known SSH2 key-type token ("invalid key specified:") -
      # garbage is never silently appended.
      key_lines = new_key_lines(key)
      if failure = invalid_key_result(key_lines)
        return failure
      end

      PreparedKey.new(key, path, key_lines)
    end

    def execute : PluginResult
      key = @params["key"]?
      return missing_param("key") unless key

      prepared = prepare_key(key)
      return prepared if prepared.is_a?(PluginResult)

      state = @params["state"]? || "present"
      check_mode = true?(@params["_ansible_check_mode"]?)
      manage_dir = @params["manage_dir"]?.nil? || true?(@params["manage_dir"]?)
      exclusive = true?(@params["exclusive"]?)
      path = prepared.path
      # keyfile() resolves follow: true to the symlink target and performs
      # every read/write/diff against it, leaving the link itself in place;
      # follow: false writes through atomic_move, which replaces the link.
      # (Target shape: ansible.posix 2.2.2, which passes follow on both
      # keyfile() calls; 2.1.0's no-write call omits it and would keep the
      # link path in the registered keyfile/before-header.)
      follow = true?(@params["follow"]?)
      keyfile = follow ? follow_realpath(path) : path

      # key_options: replaces whatever options the key line itself
      # carries (the Ansible module's parsed_options overwrite), so the line
      # is rewritten as "<key_options> <type> <blob> <comment>". Both it
      # and the comment param replace fields of the parsed key BEFORE
      # the idempotency comparison, so a difference in either is a real
      # change (Ansible module: parsed_new_key[:4] != existing_keys[blob][:4]).
      key_lines = prepared.key_lines
      if key_options = @params["key_options"]?
        key_lines = key_lines.map { |line| apply_key_options(line, key_options) }
      end
      if comment = @params["comment"]?
        key_lines = key_lines.map { |line| apply_comment(line, comment) }
      end

      original_content = File.exists?(keyfile) ? File.read(keyfile) : ""
      new_content, changed = PluginHelpers::AuthorizedKeysFile.ensure_keys(original_content, key_lines, state == "present", exclusive)

      diff = keyfile_diff(keyfile, original_content, new_content, changed)

      # keyfile()'s sshdir comes from the path AS GIVEN even when follow:
      # resolves the keysfile elsewhere, so manage_dir acts on the link's own
      # parent, not the target's.
      if error = apply_write(new_content, keyfile, changed, check_mode, manage_dir, sshdir_path: path)
        return error
      end

      # Ansible's own module returns its ENTIRE module.params dict
      # (enforce_state mutates `params` in place and main() does
      # `exit_json(**results)`), with `keyfile` (the resolved keyfile
      # path) and `changed` merged in - so every effective parameter is
      # echoed back, including the ones that were defaulted (manage_dir/
      # exclusive/validate_certs/follow) or absent (comment/key_options/
      # path come through as JSON null). Verified live against
      # ansible.posix.authorized_key 2.1.0 / ansible-core 2.19.
      #
      # Registered key order (live-verified vs ansible-core 2.19.11 +
      # ansible.posix 2.2.2, round 992000 + local container replay): the
      # params dict's own order - key, state, user, manage_dir, exclusive,
      # validate_certs, follow, path, key_options, comment - then keyfile,
      # then changed (only set on the do_write paths), and the executor's
      # failed backfill last. On the already-in-state/idempotent path the
      # module sets NO changed at all, so the executor backfills failed
      # BEFORE changed: that probe registers [..., keyfile, failed,
      # changed] - reproduced by omitting `changed` from the wire result
      # here (the executor's backfill order is failed-then-changed).
      result = PluginResult.new(changed: changed, failed: false, diff: diff, key_order: result_key_order,
        omit_changed: !changed)
      result.extra["user"] = json_string(@params["user"]?)
      result.extra["key"] = JSON::Any.new(key.as(String))
      result.extra["path"] = json_string(@params["path"]?)
      result.extra["keyfile"] = JSON::Any.new(keyfile)
      result.extra["manage_dir"] = JSON::Any.new(manage_dir)
      result.extra["state"] = JSON::Any.new(state)
      result.extra["key_options"] = json_string(@params["key_options"]?)
      result.extra["exclusive"] = JSON::Any.new(exclusive)
      result.extra["comment"] = json_string(@params["comment"]?)
      result.extra["validate_certs"] = JSON::Any.new(@params["validate_certs"]?.nil? || true?(@params["validate_certs"]?))
      result.extra["follow"] = JSON::Any.new(true?(@params["follow"]?))

      # Ansible's AnsibleModule.exit_json runs add_path_info over
      # the result dict: the stat fields appear only because the echoed
      # `path` param (null when not given) points at an existing file -
      # exactly what this mirrors (an absent `path:` param means no stat
      # fields at all, even though the keyfile itself exists).
      add_path_info(result, path) if @params["path"]?

      result
    end

    # enforce_state's do_write branch builds this dict whenever the module
    # runs in diff mode - the resolved keyfile for both headers and the
    # raw file contents around the change - which is what --diff prints as
    # "--- before: <keyfile>" (live-verified vs ansible.posix 2.2.2 /
    # ansible-core 2.21.6).
    private def keyfile_diff(path : String, before : String, after : String, changed : Bool) : JSON::Any?
      return unless changed && @diff_mode

      JSON::Any.new({
        "before_header" => JSON::Any.new(path),
        "after_header"  => JSON::Any.new(path),
        "before"        => JSON::Any.new(before),
        "after"         => JSON::Any.new(after),
      })
    end

    private def json_string(value : String?) : JSON::Any
      JSON::Any.new(value)
    end

    private URL_PREFIX = /^(http|https|ftp|file):\/\//

    @fetch_error : String = ""

    # Mirrors the Ansible module's fetch_file: file:// reads the local path,
    # http(s):// fetches over the network (validate_certs honored), and a
    # failed fetch is a task failure, never silently treated as key
    # material. ftp:// is not supported by this engine's fetch.
    private def fetch_url_key(key : String) : String?
      return key unless key.strip.matches?(URL_PREFIX)

      url = key.strip
      if url.starts_with?("file://")
        path = url.sub("file://", "")
        begin
          return File.read(path)
        rescue e
          @fetch_error = "Failed to fetch #{url}: #{e.message}"
          return nil
        end
      end

      unless url.starts_with?("http://") || url.starts_with?("https://")
        @fetch_error = "Failed to fetch #{url}: unsupported scheme"
        return nil
      end

      # Kept working (Ansible fetches http:// fine - parity), but a
      # key pulled over cleartext HTTP can be swapped in transit and
      # grant SSH access, so the fetch announces itself loudly.
      if url.starts_with?("http://")
        STDERR.puts "WARNING: fetching authorized key over cleartext HTTP (#{url}) - the key material is not integrity-protected in transit; use HTTPS"
      end

      validate = @params["validate_certs"]?.nil? || true?(@params["validate_certs"]?)
      ctx = url.starts_with?("https://") ? TLSBackend.configure(TLSBackend.new_context, verify_tls: validate) : nil
      response = HTTP::Client.get(url, tls: ctx || false)
      unless response.success?
        @fetch_error = "Failed to fetch #{url}: HTTP #{response.status_code}"
        return nil
      end
      response.body
    rescue e : Socket::Error | IO::Error | TLSBackend::Error
      @fetch_error = "Failed to fetch #{url}: #{e.message}"
      nil
    end

    # A Ansible playbook can legitimately compute an empty key
    # value at render time (weareinteractive.users' own `key: "{{
    # user.authorized_keys | default([]) | join('\n') }}"`, empty
    # whenever authorized_keys isn't set for that user). An empty key
    # must not become a blank line; dropping it leaves AuthorizedKeysFile
    # with no new keys so a plain present run is a true no-op (doesn't
    # even create the file) while exclusive=true still clears existing
    # entries, which is what the Ansible module's new_keys split does.
    private def new_key_lines(key : String) : Array(String)
      key.split("\n").reject { |line| line.empty? || line.starts_with?("#") }
    end

    private def invalid_key_result(key_lines : Array(String)) : PluginResult?
      key_lines.each do |line|
        tokens = line.split
        next if tokens.any? { |token| VALID_SSH2_KEY_TYPES.includes?(token) }

        return PluginResult.new(changed: false, failed: true, msg: "invalid key specified: #{line}")
      end
      nil
    end

    # Strips any inline options (everything before the key-type token)
    # and prefixes the given options, like the Ansible module's serialize
    # step (options are canonicalized to "type blob comment" + options).
    private def apply_key_options(line : String, key_options : String) : String
      tokens = line.split
      type_index = tokens.index { |token| VALID_SSH2_KEY_TYPES.includes?(token) }
      return "#{key_options} #{line}" unless type_index

      "#{key_options} #{tokens[type_index..].join(" ")}"
    end

    # Ansible module's comment-param overwrite: everything after the blob is
    # the comment, and a given comment: replaces it wholesale.
    private def apply_comment(line : String, comment : String) : String
      tokens = line.split
      type_index = tokens.index { |token| VALID_SSH2_KEY_TYPES.includes?(token) }
      return "#{line} #{comment}" unless type_index && type_index + 1 < tokens.size

      "#{tokens[0..(type_index + 1)].join(" ")} #{comment}"
    end

    private def resolve_path : String?
      if p = @params["path"]?
        return expand_tilde(p)
      end

      user = @params["user"]?
      return nil unless user

      home = home_directory(user)
      return nil unless home

      File.join(home, ".ssh", "authorized_keys")
    end

    # Python's os.path.realpath resolves every symlink - including a dangling
    # final one - while Crystal's File.real_path raises ENOENT in that case.
    # keyfile() passes the keysfile through realpath for follow: true even
    # before it exists, so resolve component by component.
    private def follow_realpath(path : String, depth : Int32 = 0) : String
      return path if depth > 40

      expanded : String = path
      expanded = File.expand_path(path) if depth == 0
      if File.symlink?(expanded)
        target = File.readlink(expanded)
        target = File.expand_path(target, File.dirname(expanded)) unless target.starts_with?('/')
        return follow_realpath(target, depth + 1)
      end

      dir = File.dirname(expanded)
      return expanded if dir == expanded

      File.join(follow_realpath(dir, depth + 1), File.basename(expanded))
    rescue File::Error
      path
    end

    # Ansible's keyfile() does a real pwd.getpwnam(user) lookup and
    # fails the task when the user isn't in the passwd DB - the lookup
    # also feeds the keyfile's uid/gid ownership, so it runs in normal
    # mode even when an explicit path: is given; only check mode +
    # explicit path skips it entirely (keyfile()'s early return).
    # Returns the failure result, or nil when the user exists, no user
    # was given, or the lookup is skipped.
    private def missing_user_result(check_mode : Bool) : PluginResult?
      return unless user = @params["user"]?
      return if check_mode && @params["path"]?
      return if System::User.find_by?(name: user)

      msg = check_mode ? "Either user must exist or you must provide full path to key file in check mode" : "Failed to lookup user #{user}: \"getpwnam(): name not found: '#{user}'\""
      PluginResult.new(changed: false, failed: true, msg: msg)
    end

    # Resolves a user's home directory natively via System::User
    # (which looks up through NSS, the same source getent reads).
    # Returns nil when the user doesn't exist: Ansible's
    # authorized_key does a real pwd.getpwnam(user) and fails the task
    # rather than guessing /home/<user> for a user that isn't in the
    # passwd DB (round 811277, jtprogru.profile - execute() turns this
    # into the Ansible module's failure before reaching here).
    private def home_directory(user : String) : String?
      sys_user = System::User.find_by?(name: user)
      return unless sys_user

      home = sys_user.home_directory
      return home unless home.empty?

      "/home/#{user}"
    end

    # Ansible's keyfile() creates ONLY the .ssh directory itself
    # (os.mkdir, a single level - a missing grandparent is the exact
    # "Failed to create directory" OSError Ansible fails with, not
    # something to mkdir -p through), then chowns/chmods it 0700
    # unconditionally, even when it already existed. Python's
    # os.path.dirname of a bare relative filename ("9") is "" - NOT
    # Crystal's "." - so an explicit `path: 9`-style path (the type: path
    # spec coerces the native int to "9") has an empty sshdir: manage_dir
    # fails mkdir("") with the "Failed to create directory  : [Errno 2]
    # No such file or directory: ''" fail_json, and manage_dir false hits
    # the keysfile branch's uncaught os.makedirs("") crash, whose bare
    # OSError text IS the whole failure message (live-verified vs
    # 2.19.11).
    private def apply_write(new_content : String, path : String, changed : Bool, check_mode : Bool, manage_dir : Bool,
                            sshdir_path : String? = nil) : PluginResult?
      return nil unless changed && !check_mode

      uid, gid = owner_uid_gid
      if manage_dir
        if failure = manage_sshdir(python_dirname(sshdir_path || path), uid, gid)
          return failure
        end
      else
        # In the no-manage_dir branch keyfile() creates the keysfile's own
        # directory (the followed target's), not the given path's.
        basedir = python_dirname(path)
        if !File.exists?(path) && !Dir.exists?(basedir)
          if failure = makedirs_basedir(basedir)
            return failure
          end
        end
      end
      if failure = atomic_move_write(path, new_content)
        return failure
      end
      # keyfile()'s tail: chown(keysfile) wrapped in except OSError: pass,
      # then chmod 0600.
      begin
        File.chown(path, uid, gid) unless uid == -1
      rescue File::Error
        # pass
      end
      File.chmod(path, 0o600)
      nil
    end

    # ansible.posix.authorized_key's writefile(): the new content goes to
    # a Python tempfile.mkstemp() temp under the default temp dir, then
    # AnsibleModule.atomic_move moves it into place. A direct File.write of
    # dest here diverges from real on every dest the rename ladder cannot
    # land - issue #819: a bind-mounted authorized_keys makes real's final
    # rename fail EBUSY with its "Unable to make ... failed final rename"
    # crash, while a direct open-for-write reports a different errno from a
    # different syscall entirely. Returns nil on success, or the failed
    # PluginResult carrying real's exact crash text.
    private def atomic_move_write(path : String, new_content : String) : PluginResult?
      begin
        tmp_path = python_mkstemp(python_tempfile_dir, "tmp", "")
      rescue ex : MkstempFailure
        # tempfile.mkstemp() itself failing is an uncaught OSError in real
        # - the crash brief is the bare Python error text.
        return atomic_move_crash("", ex.cause_text)
      end
      begin
        File.write(tmp_path, new_content, perm: 0o600)
      rescue ex : File::Error
        File.delete(tmp_path) if File.exists?(tmp_path)
        return PluginResult.new(changed: false, failed: true,
          msg: "Failed to write to file #{tmp_path}: #{python_os_error_text(ex, tmp_path, bytes_repr: false)}")
      end
      result = atomic_move_ladder(tmp_path, path)
      File.delete(tmp_path) if File.exists?(tmp_path)
      result
    end

    # Python's tempfile.gettempdir(): TMPDIR/TEMP/TMP, else /tmp.
    private def python_tempfile_dir : String
      ENV["TMPDIR"]? || ENV["TEMP"]? || ENV["TMP"]? || "/tmp"
    end

    # Python's tempfile.mkstemp(): an exclusively created 0600 temp named
    # <prefix><8 random><suffix> under dir. Raises MkstempFailure carrying
    # the Python-str(OSError) text so the ladder can embed it in real's
    # crash text the way the exception chain does in real.
    private def python_mkstemp(dir : String, prefix : String, suffix : String) : String
      path = File.join(dir, "#{prefix}#{python_tmp_random(8)}#{suffix}")
      file = File.new(path, "w", perm: 0o600)
      file.close
      path
    rescue ex : File::Error
      raise MkstempFailure.new(python_os_error_text(ex, path))
    end

    # Python's _RandomNameSequence characters - what real's mkstemp names
    # draw their random part from (same alphabet the copy module's stage
    # names use).
    private TMP_RANDOM_CHARS = "abcdefghijklmnopqrstuvwxyz0123456789_"

    private def python_tmp_random(count : Int) : String
      String.build(count) do |io|
        count.times { io << TMP_RANDOM_CHARS[Random::Secure.rand(TMP_RANDOM_CHARS.size)] }
      end
    end

    private class MkstempFailure < Exception
      getter cause_text : String

      def initialize(@cause_text : String)
        super(cause_text)
      end
    end

    # The [Errno N] text the way Python's str(OSError) renders it, from the
    # failing syscall's own errno - never spelled out: the wording the
    # kernel hands back is what real echoed (same reasoning as the copy
    # module's rename_errno_text). Ansible calls these syscalls with BYTES
    # paths, so the reprs are Python bytes form (b'...'); the one str-path
    # caller (writefile's own open, whose tmp_path is a str) opts out.
    private def python_os_error_text(ex : File::Error, path : String? = nil, path2 : String? = nil, bytes_repr : Bool = true) : String
      errno = ex.os_error
      base = errno.is_a?(Errno) ? "[Errno #{errno.value}] #{errno.message}" : ex.message.to_s
      return base unless path
      return "#{base}: #{PythonRepr.string(path)}" unless bytes_repr
      return "#{base}: #{PluginHelpers::FileAttrs.python_bytes_repr(path)} -> #{PluginHelpers::FileAttrs.python_bytes_repr(path2)}" if path2
      "#{base}: #{PluginHelpers::FileAttrs.python_bytes_repr(path)}"
    end

    # AnsibleModule.atomic_move (ansible-core 2.19.11,
    # module_utils/basic.py), minus the selinux branches: an optimistic
    # rename, then for the errnos real works around (EPERM/EXDEV/EACCES/
    # ETXTBSY/EBUSY - EBUSY is the bind-mounted-dest case of issue #819) a
    # mkstemp stage NEXT TO dest, the source's move into it, and the final
    # rename whose failure carries real's "Unable to make ... failed final
    # rename" crash; any other errno fails immediately, as real's "Could
    # not replace" does. Returns nil on success, or the failed PluginResult
    # whose msg is the collapsed exception-chain brief real's module crash
    # produces (outer message ": "-joined to the underlying OSError, with
    # the trailing period of the outer message stripped by the same join).
    private def atomic_move_ladder(src : String, dest : String) : PluginResult?
      dest_info = File.info?(dest)
      creating = dest_info.nil?
      if info = dest_info
        # keep_dest_attrs: the source inherits the existing dest's
        # ownership and mode, then its times are stamped to now (real's
        # chown + copystat + utime-to-now trio); only EPERM is swallowed.
        if failure = inherit_dest_attrs(src, info)
          return failure
        end
      end

      begin
        File.rename(src, dest)
      rescue ex : File::Error
        if failure = atomic_move_workaround(src, dest, dest_info, ex)
          return failure
        end
      end

      if creating
        # real's post-rename branch for a newly created dest: mode from the
        # current umask, ownership from euid (or the parent dir's group
        # under setgid) best-effort. Unreachable through authorized_key -
        # keyfile() pre-touches a missing keysfile - but the ladder stays
        # faithful to the shared atomic_move it mirrors. The chown half is
        # skipped: it needs geteuid/getegid this module never reaches this
        # branch with (see above).
        File.chmod(dest, 0o666 & ~creation_umask)
      end
      nil
    end

    # The errnos atomic_move works around before staging next to dest
    # (basic.py's own tuple: EPERM, EXDEV, EACCES, ETXTBSY, EBUSY).
    ATOMIC_MOVE_WORKAROUND_ERRNOS = [1, 13, 16, 18, 26]

    # atomic_move's keep_dest_attrs prelude (the chown + copystat +
    # utime-to-now trio), split out of the ladder: only EPERM is swallowed,
    # any other errno is real's own uncaught-OSError crash (bare Python
    # error text, no wrapper message around it).
    private def inherit_dest_attrs(src : String, info : File::Info) : PluginResult?
      begin
        File.chown(src, uid: info.owner_id.to_i, gid: info.group_id.to_i)
        File.chmod(src, info.permissions)
        File.utime(Time.local, Time.local, src)
      rescue ex : File::Error
        unless ex.os_error.try(&.value) == 1
          return atomic_move_crash("", python_os_error_text(ex, src))
        end
      end
      nil
    end

    # atomic_move's rename-failure ladder (basic.py's EPERM/EXDEV/EACCES/
    # ETXTBSY/EBUSY branch): a mkstemp stage next to dest, the source's
    # move into it, the final rename - each step's failure carrying real's
    # own crash text. Any other first-rename errno fails immediately, as
    # real's "Could not replace" does. Returns nil when the workaround
    # landed dest.
    private def atomic_move_workaround(src : String, dest : String, dest_info : File::Info?, ex : File::Error) : PluginResult?
      errno = ex.os_error.try(&.value)
      unless errno && ATOMIC_MOVE_WORKAROUND_ERRNOS.includes?(errno)
        return atomic_move_crash("Could not replace #{PythonRepr.string(dest)} with #{PythonRepr.string(src)}.",
          python_os_error_text(ex, src, dest))
      end

      stage = File.join(python_dirname(dest),
        ".ansible_tmp#{python_tmp_random(8)}#{File.basename(dest)}")
      begin
        python_mkstemp_dir(stage)
      rescue ex : MkstempFailure
        return atomic_move_crash(
          "The destination directory #{PythonRepr.string(python_dirname(dest))} is not writable by the current user.",
          ex.cause_text)
      end

      begin
        move_source_into_stage(src, stage, dest_info)
      rescue ex : File::Error
        File.delete(stage) if File.exists?(stage)
        return atomic_move_crash("Failed to replace #{PythonRepr.string(dest)} with #{PythonRepr.string(src)}.",
          python_os_error_text(ex, src, stage))
      end

      begin
        File.rename(stage, dest)
      rescue ex : File::Error
        File.delete(stage) if File.exists?(stage)
        return atomic_move_crash(
          "Unable to make #{PythonRepr.string(src)} into to #{PythonRepr.string(dest)}, failed final rename from #{PythonRepr.string(stage)}.",
          python_os_error_text(ex, stage, dest))
      end
      nil
    end

    # The mkstemp half split out of python_mkstemp so the ladder can name
    # the exact candidate path it failed on.
    private def python_mkstemp_dir(path : String) : Nil
      file = File.new(path, "w", perm: 0o600)
      file.close
    rescue ex : File::Error
      raise MkstempFailure.new(python_os_error_text(ex, path))
    end

    # shutil.move(b_src, b_tmp_dest_name, copy_function=shutil.copy): a
    # same-filesystem rename, else a copy (shutil.copy carries the source's
    # mode) + unlink of the source; then the dest-attrs reconciliation
    # (chown to the existing dest's owner/group when it differs, times to
    # now) with the same EPERM-only swallow real wraps this block in.
    private def move_source_into_stage(src : String, stage : String, dest_info : File::Info?) : Nil
      begin
        File.rename(src, stage)
      rescue ex : File::Error
        unless ex.os_error.try(&.value) == Errno::EXDEV.value
          raise ex
        end
        src_info = File.info(src, follow_symlinks: false)
        bytes = File.read(src)
        File.write(stage, bytes)
        File.chmod(stage, src_info.permissions)
        File.delete(src)
      end
      if info = dest_info
        begin
          stage_info = File.info(stage, follow_symlinks: false)
          if stage_info.owner_id != info.owner_id || stage_info.group_id != info.group_id
            File.chown(stage, uid: info.owner_id.to_i, gid: info.group_id.to_i)
          end
          File.utime(Time.local, Time.local, stage)
        rescue ex : File::Error
          unless ex.os_error.try(&.value) == 1
            raise ex
          end
        end
      end
    end

    # The crash shape for an atomic_move failure: real's module crash
    # wrapper collapses the raise's exception chain into one brief joined
    # with _text_utils.concat_message's ": " join (the outer message's
    # trailing period stripped), which is what the fatal msg echoes; the
    # [ERROR] block splits the pair back out under "<<< caused by >>>" via
    # ResultDisplay.failed_final_rename_split - the same shapes copy.cr's
    # final_rename_crash_result rides for its own rename ladder.
    private def atomic_move_crash(detail : String, cause_text : String?) : PluginResult
      joined = detail.empty? ? cause_text.to_s : "#{detail.rstrip(". ")}: #{cause_text}"
      PluginResult.module_crash(joined)
    end

    # keyfile()'s manage_dir branch: os.mkdir (a single level) when
    # missing, then the UNCAUGHT chown (unlike the keysfile one - a
    # failed chown crashes the module the same way os.mkdir's failure
    # does) and the unconditional chmod 0700, existing dir or not.
    private def manage_sshdir(sshdir : String, uid : Int32, gid : Int32) : PluginResult?
      unless Dir.exists?(sshdir)
        begin
          Dir.mkdir(sshdir)
        rescue e : File::Error
          return PluginResult.new(changed: false, failed: true,
            msg: "Failed to create directory #{sshdir} : #{os_error_text(e, sshdir)}")
        end
      end
      begin
        File.chown(sshdir, uid, gid) unless uid == -1
      rescue e : File::Error
        detail = os_error_text(e, sshdir)
        return PluginResult.module_crash(detail)
      end
      File.chmod(sshdir, 0o700)
      nil
    end

    # keyfile()'s basedir branch: os.makedirs (recursive), and an
    # OSError there is NOT fail_json'd - the uncaught crash text alone
    # is the failure message (see mount's makedirs('') twin).
    private def makedirs_basedir(sshdir : String) : PluginResult?
      begin
        FileUtils.mkdir_p(sshdir)
      rescue e : File::Error
        detail = os_error_text(e, sshdir)
        return PluginResult.module_crash(detail)
      end
      nil
    end

    # The uid/gid Ansible's keyfile() chowns everything to -
    # pwd.getpwnam(user)'s pw_uid/pw_gid. {-1, -1} (skip the chown) when
    # no user param was given (a path-only call in check mode never
    # reaches here) or the user has no passwd entry.
    private def owner_uid_gid : {Int32, Int32}
      user = @params["user"]?
      if user && (sys_user = System::User.find_by?(name: user))
        {sys_user.id.to_i32, sys_user.group_id.to_i32}
      else
        {-1, -1}
      end
    end

    # Python's os.path.dirname: the head of the last-"/" split - "" when
    # there is no separator at all (Crystal's File.dirname returns "."
    # there, which would silently write a bare relative filename).
    private def python_dirname(path : String) : String
      idx = path.rindex('/')
      return "" unless idx
      return "/" if idx == 0
      path[0...idx]
    end

    # Formats the Errno the way Python's str(OSError) does - that text
    # is exactly what the Ansible module's fail_json message embeds.
    private def os_error_text(e : File::Error, dir : String) : String
      errno = e.os_error.try(&.value)
      case errno
      when  1 then "[Errno 1] Operation not permitted: #{PythonRepr.string(dir)}"
      when  2 then "[Errno 2] No such file or directory: #{PythonRepr.string(dir)}"
      when 13 then "[Errno 13] Permission denied: #{PythonRepr.string(dir)}"
      when 20 then "[Errno 20] Not a directory: #{PythonRepr.string(dir)}"
      else         "[Errno #{errno}] #{e.message}"
      end
    end

    private def missing_param(name : String) : PluginResult
      PluginResult.new(changed: false, failed: true, msg: "Missing required parameter: #{name}")
    end
  end
end

input = STDIN.gets_to_end
config = JSON.parse(input)
plugin = Krikri::AuthorizedKeyPlugin.new(config)
plugin.run
