#!/usr/bin/env crystal

require "json"
require "../src/krikri/base_plugin"
require "../src/krikri/plugin_helpers/ansible_arg_validation"
require "../src/krikri/plugin_helpers/file_attrs"
require "../src/krikri/plugin_helpers/python_lib_gate"
require "../src/krikri/plugin_helpers/run_command_failure"
require "../src/krikri/plugin_helpers/script_remote_staging"

module Krikri
  # openssh_keypair plugin (community.crypto.openssh_keypair) - (re)
  # generates an OpenSSH private/public keypair via `ssh-keygen`. Ported
  # from the Ansible module's `opensshbin` backend (the module's own
  # default backend whenever no `passphrase` is given) - the module's
  # `cryptography`-library backend is skipped since this codebase has
  # no Python runtime to lean on.
  #
  # Unlike the Ansible module (which switches to a cryptography-only
  # backend the moment `passphrase` is set), this plugin always shells
  # to `ssh-keygen`, which itself supports `-N <passphrase>` directly -
  # same end result (an encrypted private key file), just via the CLI
  # instead of the `cryptography` library.
  #
  # The control flow follows community.crypto 3.1.1's KeypairBackend and
  # its opensshbin/cryptography subclasses instead of the module's
  # documentation: module parameters are still validated, then
  # select_backend picks a backend (before ANY of the backend
  # constructor's size/path/per-format checks - a host with no
  # ssh-keygen fails "Cannot find either..." ahead of an invalid size),
  # then KeypairBackend#_execute runs:
  #
  #   1. load the existing private key (`ssh-keygen -l -f`) and public
  #      key (.pub file) - BOTH are loaded for state=absent too, because
  #      the module's result falls back to them once nothing was
  #      generated (`size`/`type` always come from the parameters, the
  #      rest from the loaded pair - issue #2639);
  #   2. present: refuse an unloadable existing key for the regenerate
  #      modes that do not allow replacing it, then decide between
  #      generate / restore-the-public-key / leave alone;
  #   3. reload both files and apply owner/group/mode to BOTH paths;
  #   4. absent: remove what exists.
  #
  # The result dict therefore always carries size, type, filename,
  # fingerprint, public_key and comment (empty strings when no key is
  # there), and never a `msg` - real exits through exit_json(**result),
  # not fail_json.
  #
  # Parameters: path (required), type (default rsa), size, state
  # (present/absent, default present), force, regenerate (never/fail/
  # partial_idempotence [default]/full_idempotence/always), comment,
  # passphrase, owner/group/mode, check_mode.
  class OpensshKeypairPlugin < BasePlugin
    include PluginHelpers::AnsibleArgValidation
    include PluginHelpers::FileAttrs

    # The Ansible module's argument_spec plus the file-common args its
    # add_file_common_args=True injects (ansible-core 2.14's
    # Live-verified against ansible-core 2.19.11 (community.crypto
    # 3.1.1) via `{{ r | to_json }}` dumps, identical on changed,
    # unchanged, check-mode and state=absent runs (the backend's _result
    # dict always carries all six keys, then the controller adds
    # changed). No `msg`: real's exit_json(**result) never adds one, and
    # a registered result must not grow an extra key (issue #2639).
    SUCCESS_KEY_ORDER = %w[
      size type filename fingerprint public_key comment changed ansible_facts
      failed warnings
    ]

    # FILE_COMMON_ARGUMENTS: the only alias is attributes->attr).
    SPEC = {
      "state"              => [] of String,
      "size"               => [] of String,
      "type"               => [] of String,
      "force"              => [] of String,
      "path"               => [] of String,
      "comment"            => [] of String,
      "regenerate"         => [] of String,
      "passphrase"         => [] of String,
      "private_key_format" => [] of String,
      "backend"            => [] of String,
      "mode"               => [] of String,
      "owner"              => [] of String,
      "group"              => [] of String,
      "seuser"             => [] of String,
      "serole"             => [] of String,
      "selevel"            => [] of String,
      "setype"             => [] of String,
      "attributes"         => ["attr"],
      "unsafe_writes"      => [] of String,
    }

    # The regenerate modes whose existing-key validation refuses an
    # unloadable key instead of replacing it.
    UNREADABLE_KEY_REGENERATE_MODES = %w[never fail partial_idempotence]

    # The opensshbin backend's _private_key_readable: `ssh-keygen -P '' -y`
    # fails either with rc 255 or with one of these messages when the key is
    # encrypted, broken, or readable by more than its owner (ssh-keygen
    # itself refuses such a key).
    UNREADABLE_KEY_STDERR = ["is not a public key file", "incorrect passphrase", "load failed"]

    COLLECTION_MINIMUM_CRYPTOGRAPHY_VERSION = "3.3"

    # KeypairBackend._get_size's per-type minimums/choices, verbatim.
    RSA_MINIMUM_SIZE_MSG = "For RSA keys, the minimum size is 1024 bits and the default is 4096 bits. " \
                           "Attempting to use bit lengths under 1024 will cause the module to fail."
    DSA_SIZE_MSG   = "DSA keys must be exactly 1024 bits as specified by FIPS 186-2."
    ECDSA_SIZE_MSG = "For ECDSA keys, size determines the key length by selecting from one of " \
                     "three elliptic curve sizes: 256, 384 or 521 bits. " \
                     "Attempting to use bit lengths other than these three values for ECDSA keys will " \
                     "cause this module to fail."

    UNREADABLE_KEY_MSG = "Unable to read the key. The key is protected with a passphrase or broken. " \
                         "Will not proceed. To force regeneration, call the module with `generate` " \
                         "set to `full_idempotence` or `always`, or with `force=true`."

    WRONG_TYPE_OR_SIZE_MSG = "Key has wrong type and/or size. Will not proceed. " \
                             "To force regeneration, call the module with `generate` set to " \
                             "`partial_idempotence`, `full_idempotence` or `always`, or with `force=true`."

    MISSING_PUBLIC_KEY_MSG = "The public key is missing or does not match the private key. " \
                             "Unable to regenerate the public key."

    # A private key as PrivateKey.from_string reads it out of
    # `ssh-keygen -l -f` - "<bits> SHA256:... [comment] (TYPE)".
    private record KeyInfo, bits : Int32, key_type : String, fingerprint : String

    # A .pub line - PublicKey.load's "type data [comment]".
    private record PublicKeyInfo, type_string : String, data : String, comment : String

    # Everything one run resolved up front, so the two state branches read
    # like the backend's own _execute.
    private record Context,
      path : String,
      pub_path : String,
      type : String,
      size : Int32,
      backend : String,
      ssh_keygen : String,
      check_mode : Bool,
      passphrase : String,
      comment : String?,
      regenerate : String,
      original_private : KeyInfo?,
      original_public : PublicKeyInfo?

    def execute : PluginResult
      if err = validate_arguments
        return err
      end

      # The module's `path` is an Ansible `path` type: os.path.expanduser
      # (os.path.expandvars(value)) before anything looks at it, so a
      # `$HOME/...` spelling resolves like `~/...` (issue #2639).
      path = expand_tilde(expand_dollar_vars(@params["path"]))
      state = @params["state"]? || "present"
      type = @params["type"]? || "rsa"

      common = resolve_common(path, type)
      return common if common.is_a?(PluginResult)
      context = common.as(Context)

      if state == "absent"
        return remove(context)
      end

      ensure_present(context)
    end

    # select_backend, the backend constructor's size/path/per-backend-param
    # checks (in that order - a host with no ssh-keygen outranks an invalid
    # size) and the original pair both states report from.
    private def resolve_common(path : String, type : String) : Context | PluginResult
      backend_result = select_backend
      return backend_result if backend_result.is_a?(PluginResult)
      backend = backend_result.as(String)

      size_result = resolve_size(type, @params["size"]?.try(&.to_i))
      return size_result if size_result.is_a?(PluginResult)

      if path_err = validate_path(path)
        return path_err
      end

      if backend_err = validate_backend_params(backend, type)
        return backend_err
      end

      pub_path = "#{path}.pub"
      ssh_keygen = resolve_ssh_keygen
      Context.new(
        path: path,
        pub_path: pub_path,
        type: type,
        size: size_result.as(Int32),
        backend: backend,
        ssh_keygen: ssh_keygen,
        check_mode: true?(@params["_ansible_check_mode"]?),
        passphrase: @params["passphrase"]? || "",
        comment: @params["comment"]?,
        regenerate: true?(@params["force"]?) ? "always" : (@params["regenerate"]? || "partial_idempotence"),
        original_private: load_private_key(ssh_keygen, path),
        original_public: load_public_key(pub_path)
      )
    end

    private def ensure_present(ctx : Context) : PluginResult
      if key_unloadable?(ctx)
        return PluginResult.new(changed: false, failed: true, msg: UNREADABLE_KEY_MSG)
      end

      changed = settle_keypair(ctx)
      return changed if changed.is_a?(PluginResult)
      apply_permissions(ctx, changed.as(Bool))
    end

    # KeypairBackend._validate_key_load: an existing private key that the
    # backend cannot load aborts every regenerate mode except the two that
    # explicitly allow replacing a broken key.
    private def key_unloadable?(ctx : Context) : Bool
      File.exists?(ctx.path) && UNREADABLE_KEY_REGENERATE_MODES.includes?(ctx.regenerate) &&
        (ctx.original_private.nil? || !private_key_readable?(ctx))
    end

    # The generate / restore-the-public-key / leave-alone decision, as the
    # `changed` it produces (or the failure it raises).
    private def settle_keypair(ctx : Context) : Bool | PluginResult
      decision = should_generate(ctx.original_private, ctx.size, ctx.type, ctx.regenerate)
      return decision if decision.is_a?(PluginResult)

      if decision.as(Bool)
        return true if ctx.check_mode
        generated = generate(ctx)
        return generated if generated.is_a?(PluginResult)
        return true
      end

      valid = public_key_valid(ctx)
      return valid if valid.is_a?(PluginResult)
      return false if valid.as(Bool)
      return true if ctx.check_mode
      restored = restore_public_key(ctx)
      return restored if restored.is_a?(PluginResult)
      true
    end

    # KeypairBackend#_execute reloads both files after the branch above
    # (even when nothing was touched) and reports "private_key or
    # original_private_key" - so a check-mode preview of a key that is
    # about to be regenerated still reports the OLD key's fingerprint and
    # public_key - then walks _update_permissions for both paths (private
    # key first, so a refused chown on it wins).
    private def apply_permissions(ctx : Context, changed : Bool) : PluginResult
      private_key = load_private_key(ctx.ssh_keygen, ctx.path) || ctx.original_private
      public_key = load_public_key(ctx.pub_path) || ctx.original_public

      {ctx.path, ctx.pub_path}.each do |target|
        permissions = update_permissions(target, ctx.check_mode)
        return permissions if permissions.is_a?(PluginResult)
        changed = true if permissions.as(Bool)
      end

      report(ctx.path, ctx.type, ctx.size, changed, private_key, public_key)
    end

    # AnsibleModule validation order (ArgumentSpecValidator.validate):
    # required -> types (spec declaration order) -> choices ->
    # mutually_exclusive -> unsupported (deferred last). No
    # required_together/required_if on this module.
    private def validate_arguments : PluginResult?
      return missing_required_error(["path"]) unless @params["path"]?

      if raw = @params["size"]?
        return int_type_error("size", raw) unless raw.to_i32?
      end
      %w[force unsafe_writes].each do |param|
        if raw = @params[param]?
          return bool_type_error(param, raw) unless bool_convertible?(raw)
        end
      end

      {"state"              => %w[present absent],
       "type"               => %w[rsa dsa rsa1 ecdsa ed25519],
       "regenerate"         => %w[never fail partial_idempotence full_idempotence always],
       "private_key_format" => %w[auto pkcs1 pkcs8 ssh],
       "backend"            => %w[auto cryptography opensshbin]}.each do |param, allowed|
        if value = @params[param]?
          unless allowed.includes?(value)
            return choices_error(param, allowed, value)
          end
        end
      end

      unsupported = unsupported_param_keys(@params, SPEC)
      unless unsupported.empty?
        return unsupported_params_error("community.crypto.openssh_keypair", unsupported, SPEC)
      end
      nil
    end

    private def resolve_size(type : String, requested : Int32?) : Int32 | PluginResult
      case type
      when "rsa", "rsa1"
        size = requested || 4096
        return PluginResult.new(changed: false, failed: true, msg: RSA_MINIMUM_SIZE_MSG) if size < 1024
        size
      when "dsa"
        size = requested || 1024
        return PluginResult.new(changed: false, failed: true, msg: DSA_SIZE_MSG) if size != 1024
        size
      when "ecdsa"
        size = requested || 256
        return PluginResult.new(changed: false, failed: true, msg: ECDSA_SIZE_MSG) unless [256, 384, 521].includes?(size)
        size
      else # ed25519 - user size is ignored
        256
      end
    end

    # OpensshModule._check_if_base_dir: the message names the directory
    # WITHOUT quoting it and the failure carries it as `name:` - a task's
    # fatal line prints both (`{"changed": false, "msg": "...", "name":
    # "..."}`, issue #2639).
    private def validate_path(path : String) : PluginResult?
      base_dir = File.dirname(path)
      unless Dir.exists?(base_dir)
        result = PluginResult.new(changed: false, failed: true,
          msg: "The directory #{base_dir} does not exist or the file is not a directory")
        result.extra["name"] = JSON::Any.new(base_dir)
        return result
      end

      if File.directory?(path)
        return PluginResult.new(changed: false, failed: true, msg: "#{path} is a directory. Please specify a path to a file.")
      end

      nil
    end

    # Real select_backend + the two backend constructors' availability
    # halves, in real order. backend=auto picks opensshbin whenever the
    # ssh-keygen binary exists and no passphrase was given, then falls
    # back to the cryptography library; explicit backends fail with
    # their own availability messages.
    private def select_backend : String | PluginResult
      backend = @params["backend"]? || "auto"
      passphrase = @params["passphrase"]?
      can_use_opensshbin = !!Process.find_executable("ssh-keygen")
      can_use_cryptography = cryptography_available?

      if backend == "auto"
        if can_use_opensshbin && !passphrase
          backend = "opensshbin"
        elsif can_use_cryptography
          backend = "cryptography"
        else
          return PluginResult.new(changed: false, failed: true,
            msg: "Cannot find either the OpenSSH binary in the PATH or cryptography >= #{COLLECTION_MINIMUM_CRYPTOGRAPHY_VERSION} installed on this system")
        end
      end

      if backend == "opensshbin"
        return PluginResult.new(changed: false, failed: true,
          msg: "Cannot find the OpenSSH binary in the PATH") unless can_use_opensshbin
        return backend
      end

      unless can_use_cryptography
        return PluginResult.new(changed: false, failed: true,
          msg: Krikri.missing_required_lib_message("cryptography >= #{COLLECTION_MINIMUM_CRYPTOGRAPHY_VERSION}", python_interpreter))
      end
      backend
    end

    # The two backend constructors' own parameter checks. They run after
    # KeypairBackend.__init__'s size/path validation, not before it.
    private def validate_backend_params(backend : String, type : String) : PluginResult?
      if backend == "opensshbin"
        if (@params["private_key_format"]? || "auto") != "auto"
          return PluginResult.new(changed: false, failed: true,
            msg: "'auto' is the only valid option for 'private_key_format' when 'backend' is not 'cryptography'")
        end
      elsif type == "rsa1"
        return PluginResult.new(changed: false, failed: true,
          msg: "RSA1 keys are not supported by the cryptography backend")
      end
      nil
    end

    # The cryptography library's availability, probed through the
    # target's python3 (the same way real imports it). Only consulted
    # when the opensshbin path is unavailable - matches Ansible's
    # can_use_cryptography short-circuit in select_backend.
    private def cryptography_available? : Bool
      ["python3", "python"].each do |interpreter|
        next unless Process.find_executable(interpreter)
        probe = "import cryptography\n" \
                "from cryptography.hazmat.primitives.serialization import Encoding\n" \
                "parts = cryptography.__version__.split('.')\n" \
                "print('yes' if (int(parts[0]), int(parts[1])) >= (3, 3) else 'no')"
        io = IO::Memory.new
        status = Process.run(interpreter, {"-c", probe}, output: io, error: Process::Redirect::Close)
        next unless status.success?
        return io.to_s.strip == "yes"
      end
      false
    end

    private def python_interpreter : String
      ["python3", "python"].each do |interpreter|
        next unless Process.find_executable(interpreter)
        io = IO::Memory.new
        status = Process.run(interpreter, {"-c", "import os, sys; print(os.path.realpath(sys.executable))"}, output: io, error: Process::Redirect::Close)
        return io.to_s.strip if status.success?
      end
      "python3"
    end

    # KeygenCommand holds module.get_bin_path("ssh-keygen", True) and every
    # exec goes through that absolute path - which is also the path a
    # failing exec names in its `cmd`.
    private def resolve_ssh_keygen : String
      Process.find_executable("ssh-keygen") || "ssh-keygen"
    end

    # KeygenCommand.get_private_key: `ssh-keygen -l -f`, whose first field
    # is the bit length, the second the fingerprint and the last the
    # parenthesized key type. PrivateKey.from_string raises on rc != 0,
    # which KeypairBackend._load_private_key swallows into None.
    private def load_private_key(ssh_keygen : String, path : String) : KeyInfo?
      return nil unless File.exists?(path)
      result = run_keygen(ssh_keygen, ["-l", "-f", path])
      return nil unless result[:exit_code] == 0

      fields = result[:stdout].split
      return nil if fields.size < 2
      bits = fields[0].to_i?
      return nil unless bits
      last = fields[-1]
      return nil unless last.starts_with?('(') && last.ends_with?(')')
      KeyInfo.new(bits, last[1..-2].downcase, fields[1])
    end

    # PublicKey.load: the first two whitespace-separated fields plus the
    # rest as the comment; a line with fewer than two fields is not a key.
    private def load_public_key(pub_path : String) : PublicKeyInfo?
      return nil unless File.exists?(pub_path)
      content = File.read(pub_path).strip(" \n")
      fields = content.split(' ', 3)
      return nil if fields.size < 2
      PublicKeyInfo.new(fields[0], fields[1], fields.size > 2 ? fields[2] : "")
    rescue File::Error
      nil
    end

    # The opensshbin backend's _private_key_readable (`ssh-keygen -P '' -y`)
    # and the cryptography backend's passphrase dance - which treats a key
    # it can load withOUT the passphrase as unreadable when one was given
    # (cryptography >= 3.0 no longer rejects that itself).
    private def private_key_readable?(ctx : Context) : Bool
      if ctx.backend == "opensshbin"
        result = run_keygen(ctx.ssh_keygen, ["-P", "", "-y", "-f", ctx.path])
        return false if result[:exit_code] == 255
        return UNREADABLE_KEY_STDERR.none? { |marker| result[:stderr].includes?(marker) }
      end

      return false unless ssh_keygen_opens?(ctx.ssh_keygen, ctx.path, ctx.passphrase)
      ctx.passphrase.empty? || !ssh_keygen_opens?(ctx.ssh_keygen, ctx.path, "")
    end

    private def ssh_keygen_opens?(ssh_keygen : String, path : String, passphrase : String) : Bool
      run_keygen(ssh_keygen, ["-P", passphrase, "-y", "-f", path])[:exit_code] == 0
    end

    # KeypairBackend._should_generate + _private_key_valid: a missing key is
    # always generated, `never` never is, `fail` refuses a key whose size or
    # TYPE does not match (a 256-bit ed25519 key is not a valid 256-bit
    # ecdsa one), and the two idempotence modes regenerate exactly those.
    private def should_generate(private_key : KeyInfo?, size : Int32, type : String, regenerate : String) : Bool | PluginResult
      return true if private_key.nil?

      case regenerate
      when "never"
        false
      when "fail"
        return false if private_key_valid?(private_key, size, type)
        PluginResult.new(changed: false, failed: true, msg: WRONG_TYPE_OR_SIZE_MSG)
      when "partial_idempotence", "full_idempotence"
        !private_key_valid?(private_key, size, type)
      else # always
        true
      end
    end

    # _private_key_valid: size AND type; the opensshbin backend's own
    # _private_key_valid_backend always answers True (the cryptography
    # backend's format comparison is not modelled here).
    private def private_key_valid?(private_key : KeyInfo, size : Int32, type : String) : Bool
      private_key.bits == size && private_key.key_type == type
    end

    # KeypairBackend._public_key_valid: the .pub must carry exactly the key
    # `ssh-keygen -y` derives from the private key, and - when `comment` was
    # requested - that comment. PublicKey.__eq__ ignores the comment only
    # when one side has none, which is why a missing `comment:` never makes
    # a stale comment a change.
    private def public_key_valid(ctx : Context) : Bool | PluginResult
      public_key = ctx.original_public
      return false if public_key.nil?

      args = derive_public_key_args(ctx)
      derived = run_keygen(ctx.ssh_keygen, args)
      # KeygenCommand.get_matching_public_key is called with check_rc=True
      # here, so a private key `-l` could read but `-y` cannot is a
      # run_command failure, not a task-level message.
      return command_failure(ctx.ssh_keygen, args, derived) unless derived[:exit_code] == 0

      fields = derived[:stdout].strip("\n").split(' ', 3)
      return false if fields.size < 2
      return false unless public_key.type_string == fields[0] && public_key.data == fields[1]
      # The candidate's comment is set to the requested one; __eq__ skips
      # the comparison when either side's comment is None.
      ctx.comment.nil? || public_key.comment == ctx.comment
    end

    # KeypairBackend._generate: ssh-keygen writes BOTH files into
    # module.tmpdir and only then are they moved into place, so a failed
    # generation never leaves half a keypair behind.
    private def generate(ctx : Context) : PluginResult?
      staging = staging_dir

      begin
        temp_private = File.join(staging, File.basename(ctx.path))
        temp_public = "#{temp_private}.pub"

        # generate_keypair's argv, verbatim: -N '' and -C '' are ALWAYS
        # passed, so a task without `comment:` produces a key with an EMPTY
        # comment instead of ssh-keygen's user@host default (issue #2639),
        # and ed25519 still gets its fixed -b 256.
        args = ["-q", "-N", ctx.passphrase, "-b", ctx.size.to_s, "-t", ctx.type,
                "-f", temp_private, "-C", ctx.comment || ""]
        result = run_keygen(ctx.ssh_keygen, args)
        return command_failure(ctx.ssh_keygen, args, result) unless result[:exit_code] == 0

        move_into_place(temp_private, ctx.path)
        move_into_place(temp_public, ctx.pub_path)
        nil
      ensure
        cleanup_staging_dir(staging)
      end
    end

    # KeypairBackend._restore_public_key: when the .pub is missing, corrupt
    # or belongs to another key, the private key is the source of truth -
    # the .pub is rewritten from `ssh-keygen -y` (whose expanded line
    # carries the private key's comment) and, when `comment:` was
    # requested, ssh-keygen -c is asked to apply it. ssh-keygen itself
    # refuses to rewrite the comment when the private key already carries
    # the requested one, which is why a restored .pub can legitimately end
    # up with no comment at all (issue #2639's drift case).
    private def restore_public_key(ctx : Context) : PluginResult?
      args = derive_public_key_args(ctx)
      derived = run_keygen(ctx.ssh_keygen, args)
      unless derived[:exit_code] == 0
        if derived[:exit_code] == 255 || UNREADABLE_KEY_STDERR.any? { |marker| derived[:stderr].includes?(marker) }
          return PluginResult.new(changed: false, failed: true, msg: MISSING_PUBLIC_KEY_MSG)
        end
        return command_failure(ctx.ssh_keygen, args, derived)
      end

      staging = staging_dir
      begin
        # OpensshKeypair.load(no_public_key=True) rebuilds the public key
        # with comment="" and PublicKey.__str__ drops it, so the restored
        # file carries only "type data" - both real backends do this, and
        # the requested comment (when there is one) is applied afterwards.
        temp_public = File.join(staging, File.basename(ctx.pub_path))
        # PublicKey.__str__ is "type data" only; the -y line's comment is
        # dropped here and re-applied through update_comment below.
        derived_fields = derived[:stdout].strip("\n").split(' ', 3)
        return PluginResult.new(changed: false, failed: true, msg: MISSING_PUBLIC_KEY_MSG) if derived_fields.size < 2
        File.write(temp_public, "#{derived_fields[0]} #{derived_fields[1]}\n")
        File.chmod(temp_public, File.exists?(ctx.pub_path) ? (File.info(ctx.pub_path).permissions.value & 0o7777) : 0o644)
        move_into_place(temp_public, ctx.pub_path)
      ensure
        cleanup_staging_dir(staging)
      end

      return update_comment(ctx) if ctx.comment
      nil
    end

    # KeygenCommand.update_comment: a private key the module cannot open for
    # writing is chmod'd to 0600 first, then `ssh-keygen -q -c -C <comment>
    # -f <path>` rewrites the comment inside the private key AND the .pub.
    private def update_comment(ctx : Context) : PluginResult?
      comment = ctx.comment || ""
      # The cryptography backend rebuilds the .pub from its in-memory
      # keypair with the requested comment, so the comment is applied
      # unconditionally.
      return rewrite_public_key_comment(ctx.pub_path, comment) unless ctx.backend == "opensshbin"

      begin
        File.chmod(ctx.path, 0o600) unless File::Info.writable?(ctx.path)
      rescue File::Error
        # KeygenCommand.update_comment turns this into its own ValueError
        # message; ssh-keygen then reports the unwritable key itself.
      end

      args = ["-q", "-c", "-C", comment, "-f", ctx.path]
      result = run_keygen(ctx.ssh_keygen, args)
      return nil if result[:exit_code] == 0
      command_failure(ctx.ssh_keygen, args, result)
    end

    # AnsibleModule.set_fs_attributes_if_different for one path. In check
    # mode the setters compute whether they WOULD change the file and touch
    # nothing - a check-mode run must not chmod/chown the pair (issue
    # #2639); a missing path counts as changed there
    # (check_file_absent_if_check_mode).
    private def update_permissions(path : String, check_mode : Bool) : Bool | PluginResult
      unless File.exists?(path)
        # check_file_absent_if_check_mode counts a missing path as changed
        # only in check mode; outside it the setters no-op on it.
        return check_mode
      end

      if check_mode
        # The owner/group names are still resolved (an unknown one fails
        # the task in check mode exactly like outside it).
        changed = false
        if owner = @params["owner"]?
          changed = true if before_uid(path) != resolve_owner_uid(owner)
        end
        if group = @params["group"]?
          changed = true if before_gid(path) != resolve_group_gid(group)
        end
        if mode = @params["mode"]?
          if numeric = parse_mode(mode)
            changed = true if before_mode(path) != numeric
          end
        end
        return changed
      end

      changed, failure = apply_file_attrs(path, false)
      failure || changed
    end

    private def report(path : String, type : String, size : Int32, changed : Bool,
                       private_key : KeyInfo?, public_key : PublicKeyInfo?) : PluginResult
      PluginResult.new(
        changed: changed,
        failed: false,
        key_order: SUCCESS_KEY_ORDER,
        size: size,
        type: type,
        filename: path,
        fingerprint: private_key.try(&.fingerprint) || "",
        # PublicKey.__str__ is "type data" - the comment rides `comment:`.
        public_key: public_key ? "#{public_key.type_string} #{public_key.data}" : "",
        comment: public_key.try(&.comment) || ""
      )
    end

    # KeypairBackend._execute's absent branch: both files are removed, and
    # the result still reports the key that was loaded BEFORE removal
    # (fingerprint/public_key/comment of what is now gone).
    private def remove(ctx : Context) : PluginResult
      exists = File.exists?(ctx.path) || File.exists?(ctx.pub_path)
      if exists && !ctx.check_mode
        File.delete(ctx.path) if File.exists?(ctx.path)
        File.delete(ctx.pub_path) if File.exists?(ctx.pub_path)
      end
      report(ctx.path, ctx.type, ctx.size, exists, ctx.original_private, ctx.original_public)
    end

    # basic.py's atomic_move/preserved_copy pair behind
    # OpensshModule._safe_secure_move: a destination that already exists
    # keeps ITS owner and mode (a regenerated .pub that was chmod'd to
    # 0600 does not silently become 0644), a fresh one keeps the staged
    # file's own mode.
    private def move_into_place(source : String, destination : String) : Nil
      if File.exists?(destination)
        info = File.info(destination)
        begin
          File.chmod(source, info.permissions.value & 0o7777)
          File.chown(source, uid: info.owner_id.to_i, gid: info.group_id.to_i)
        rescue File::Error
          # EPERM is swallowed by real's atomic_move too.
        end
      end
      atomic_move(source, destination)
    end

    # module.tmpdir's shape: the per-task ansible-tmp-<time>-<pid>-<rand>
    # directory under remote_tmp, created 0700 and removed again once the
    # staged files are gone (krikri has no executor-level tmpdir cleanup).
    private def staging_dir : String
      if basedir = module_remote_tmp
        dir = File.join(basedir, PluginHelpers::ScriptRemoteStaging.tmp_dir_name)
        Dir.mkdir_p(dir, mode: 0o700)
        return dir
      end

      # basic.py's tempfile.mkdtemp(dir=None) fallback, same shape get_url
      # uses for an uncreatable remote_tmp.
      chars = "abcdefghijklmnopqrstuvwxyz0123456789_"
      suffix = String.build(8) { |builder| 8.times { builder << chars[Random.rand(chars.size)] } }
      dir = File.join(Dir.tempdir, "ansible-moduletmp-#{sprintf("%.7f", Time.local.to_unix_f)}-#{suffix}")
      Dir.mkdir(dir, 0o700)
      dir
    end

    private def cleanup_staging_dir(dir : String) : Nil
      basename = File.basename(dir)
      return unless basename.starts_with?("ansible-tmp-") || basename.starts_with?("ansible-moduletmp-")
      Dir.delete(dir)
    rescue
      # rmdir only succeeds on an empty directory - never something to
      # report.
    end

    # KeygenCommand.get_matching_public_key always asks ssh-keygen to
    # expand the private key without a passphrase; the cryptography
    # backend derives it from the decrypted key instead, which is the same
    # `-y` run with the task's passphrase.
    private def derive_public_key_args(ctx : Context) : Array(String)
      ["-P", ctx.backend == "opensshbin" ? "" : ctx.passphrase, "-y", "-f", ctx.path]
    end

    # KeypairBackendCryptography._update_comment: rewrite the .pub as
    # "type data <comment>" without shelling out to ssh-keygen -c (whose
    # "no change to comment" short-circuit has no cryptography
    # equivalent).
    private def rewrite_public_key_comment(pub_path : String, comment : String) : PluginResult?
      return nil unless File.exists?(pub_path)
      fields = File.read(pub_path).strip(" \n").split(' ', 3)
      return nil if fields.size < 2
      File.write(pub_path, "#{fields[0]} #{fields[1]}#{comment.empty? ? "" : " #{comment}"}\n")
      nil
    end

    private def run_keygen(ssh_keygen : String, args : Array(String)) : NamedTuple(exit_code: Int32, stdout: String, stderr: String)
      stdout = IO::Memory.new
      stderr = IO::Memory.new
      status = Process.run(ssh_keygen, args, output: stdout, error: stderr)
      {exit_code: status.exit_code, stdout: stdout.to_s, stderr: stderr.to_s}
    end

    # run_command(check_rc=True): msg is the sanitized stderr without its
    # trailing newline, and the command line rides `cmd` - shlex-quoted the
    # way basic.py's _clean_args renders it.
    private def command_failure(ssh_keygen : String, args : Array(String),
                                result : NamedTuple(exit_code: Int32, stdout: String, stderr: String)) : PluginResult
      PluginHelpers::RunCommandFailure.nonzero_exit(
        ([ssh_keygen] + args).map { |token| Shell.quote_arg(token) }.join(' '),
        result[:exit_code], result[:stdout], result[:stderr])
    end
  end
end

# Plugin entry point
input = STDIN.gets_to_end
config = JSON.parse(input)

plugin = Krikri::OpensshKeypairPlugin.new(config)
plugin.run
