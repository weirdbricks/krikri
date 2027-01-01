#!/usr/bin/env crystal

require "json"
require "openssl"
require "base64"
require "../src/krikri/base_plugin"
require "../src/krikri/plugin_helpers/openssl_pkey"
require "../src/krikri/plugin_helpers/python_lib_gate"
require "../src/krikri/plugin_helpers/x509_cert_info"

module Krikri
  # openssl_privatekey plugin (community.crypto.openssl_privatekey) -
  # generates TLS/SSL private keys.
  #
  # Backed by libcrypto's own EVP keygen/serialization (see
  # `plugin_helpers/openssl_pkey.cr`): the Ansible module dropped its own
  # openssl-CLI backend in favour of Python's `cryptography` library, and
  # this plugin does the equivalent natively - there is no Python runtime
  # on the target, and the `openssl` CLI binary is absent from minimal
  # containers, which made every generation die with "Error executing
  # process: 'openssl': No such file or directory". The file formats it
  # produces (PKCS#1/PKCS#8/raw, optionally encrypted) are standard.
  # Every behavior below was
  # differentialed against the Ansible module (community.crypto 3.1.1,
  # ansible-core 2.19.4) rather than read off the docs alone, including
  # the idempotency matrix, which is the part roles actually depend on:
  #
  #   existing key, same type/size          -> ok (no change)
  #   size or type differs                  -> regenerated (changed)
  #   wrong passphrase / none / unexpected  -> regenerated (changed),
  #                                            NOT a failure, under the
  #                                            default full_idempotence
  #   regenerate: never + mismatch          -> ok (no change)
  #   format: pkcs8 over an existing pkcs1  -> regenerated (changed);
  #                                            format_mismatch: convert
  #                                            converts in place instead
  #   default format (auto_ignore)          -> an existing key's format
  #                                            is never held against it
  #
  # Parameters: path (required), state, force, backup, size, type,
  # curve, passphrase, cipher, format, format_mismatch, regenerate,
  # return_content, owner/group/mode, check_mode. select_crypto_backend
  # is accepted and ignored (there is only one backend here).
  class OpensslPrivatekeyPlugin < BasePlugin
    include PluginHelpers::FileAttrs
    Pkey      = PluginHelpers::Pkey
    NID_RSA   = PluginHelpers::Pkey::NID_RSA
    NID_DSA   = PluginHelpers::Pkey::NID_DSA
    NID_EC    = PluginHelpers::Pkey::NID_EC
    TYPE_NIDS = PluginHelpers::Pkey::TYPE_NIDS

    # community.crypto names curves per the IANA TLS registry; the
    # openssl CLI wants its own name for exactly one of them
    # (`secp256r1` is `prime256v1` there, and `genpkey` rejects the IANA
    # spelling outright rather than aliasing it). Every other curve
    # below is spelled identically by both, and is listed anyway so an
    # unsupported name fails with the Ansible module's own error text
    # rather than a raw openssl one.
    CURVE_ALIASES = {
      "secp256r1" => "prime256v1",
      "secp192r1" => "prime192v1",
    }

    # Order matters: it is printed verbatim in the "value of curve must
    # be one of: ..." failure message, which is matched against the real
    # module's own argspec error.
    KNOWN_CURVES = %w[
      secp224r1 secp256k1 secp256r1 secp384r1 secp521r1 secp192r1
      brainpoolP256r1 brainpoolP384r1 brainpoolP512r1
      sect163k1 sect163r2 sect233k1 sect233r1 sect283k1 sect283r1
      sect409k1 sect409r1 sect571k1 sect571r1
    ]

    EDWARDS_TYPES = %w[Ed25519 Ed448 X25519 X448]

    # Live-verified against ansible-core 2.19.11 (community.crypto
    # 3.1.1) via `{{ r | to_json }}` dumps, identical on changed,
    # unchanged, check-mode and state=absent runs. Variant positions
    # confirmed live too: curve sits after fingerprint (before diff),
    # privatekey after curve, backup_file after changed, warnings last.
    SUCCESS_KEY_ORDER = %w[
      type size fingerprint curve privatekey diff filename changed
      backup_file failed warnings
    ]

    # The destination's key facts as they were before this task touched
    # anything - the `before` half of the result's `diff`, captured once
    # because the module reads the file at construction time
    # (PrivateKeyModule#__init__ -> set_existing).
    @before_info : JSON::Any?

    def execute : PluginResult # ameba:disable Metrics/CyclomaticComplexity
      path = @params["path"]?
      return failure("state is present but all of the following are missing: path") unless path

      path = expand_tilde(path)
      state = @params["state"]? || "present"
      check_mode = true?(@params["_ansible_check_mode"]?)

      type = @params["type"]? || "RSA"
      size = (@params["size"]? || "4096").to_i
      curve = @params["curve"]?

      # main() checks the destination directory and selects the backend
      # (the cryptography gate) before dispatching on state, so state=absent
      # hits both too.
      base_dir = File.dirname(path)
      unless Dir.exists?(base_dir)
        return PluginResult.new(changed: false, failed: true,
          msg: "The directory #{base_dir} does not exist or the file is not a directory",
          name: base_dir)
      end
      if gate = cryptography_gate_failure
        return gate
      end

      if state == "absent"
        return remove(path, check_mode, type, size, curve)
      end

      passphrase = explicit_null_param?("passphrase") ? nil : @params["passphrase"]?
      cipher = @params["cipher"]? || "auto"
      format = @params["format"]? || "auto_ignore"
      format_mismatch = @params["format_mismatch"]? || "regenerate"
      regenerate = @params["regenerate"]? || "full_idempotence"
      force = true?(@params["force"]?)

      handle_present(path, type, size, curve, passphrase, cipher, format,
        format_mismatch, regenerate, force)
    end

    private def handle_present(path : String, type : String, size : Int32, curve : String?, # ameba:disable Metrics/CyclomaticComplexity
                               passphrase : String?, cipher : String, format : String,
                               format_mismatch : String, regenerate : String, force : Bool) : PluginResult
      if error = curve_failure(type, curve)
        return error
      end

      if File.directory?(path)
        return failure("Error while loading #{path} - [Errno 21] Is a directory: '#{path}'")
      end
      if File.exists?(path)
        begin
          File.open(path, "rb") { |_file| }
        rescue ex : IO::Error
          detail =
            if errno = ex.os_error
              "[Errno #{errno.value}] #{errno.message}: '#{path}'"
            else
              ex.message || "Unknown error"
            end
          return failure("Error while loading #{path} - #{detail}")
        end
      end
      existing = File.exists?(path)
      @before_info = key_info_file(path)
      # Mirrors PrivateKeyBackend#needs_regeneration exactly, including
      # the order of its checks - the passphrase check comes first and
      # short-circuits the type/size one, because a key that cannot be
      # decrypted cannot be inspected either.
      if force || regenerate == "always" || !existing
        regen = true
      else
        outcome = passphrase_and_size_outcome(path, passphrase, type, size, curve, regenerate)
        return outcome if outcome.is_a?(PluginResult)
        regen = outcome == true

        outcome = format_outcome(regen, format_mismatch, path, type, format, regenerate)
        return outcome if outcome.is_a?(PluginResult)
        regen = true if outcome == true
      end

      convert = convert_needed?(regen, existing, format_mismatch, path, type, format)
      return write_key(regen, convert, path, type, size, curve, passphrase, cipher, format) if regen || convert

      # No regeneration needed - owner/group/mode drift is still a real
      # change, exactly as the Ansible module reports it (it runs the file
      # attribute step unconditionally). In check mode the drift is only
      # reported, never applied (real's set_fs_attributes_if_different).
      begin
        changed, failure = apply_attrs_status(path, default_mode: true,
          check_mode: true?(@params["_ansible_check_mode"]?))
        return failure if failure
        result(changed, path, type, size, curve, nil)
      rescue ex : OwnerLookupFailure
        file_attr_lookup_failure(path, ex)
      end
    end

    # community.crypto's assert_required_cryptography_version, joined with
    # the interpreter real would run the module under (the task's pin wins
    # over discovery, as in Ansible's _get_shebang).
    private def cryptography_gate_failure : PluginResult?
      return nil unless msg = Krikri.cryptography_gate(Krikri.interpreter_from_vars(@vars))
      failure(msg)
    end

    private def curve_failure(type : String, curve : String?) : PluginResult?
      return nil unless type == "ECC"
      return failure("curve must be specified for type=ECC") unless curve
      unless KNOWN_CURVES.includes?(curve)
        return failure("value of curve must be one of: #{KNOWN_CURVES.join(", ")}, got: #{curve}")
      end
      nil
    end

    private def passphrase_and_size_outcome(path : String, passphrase : String?, type : String,
                                            size : Int32, curve : String?,
                                            regenerate : String) : PluginResult | Bool
      unless passphrase_ok?(path, passphrase)
        return failure("Unable to read the key. The key is protected with a another passphrase / no passphrase or broken." \
                       " Will not proceed. To force regeneration, call the module with `generate`" \
                       " set to `full_idempotence` or `always`, or with `force=true`.") unless regenerate == "full_idempotence"
        return true
      end

      return false if regenerate == "never" || size_and_type_match?(path, passphrase, type, size, curve)
      return failure("Key has wrong type and/or size." \
                     " Will not proceed. To force regeneration, call the module with `generate`" \
                     " set to `partial_idempotence`, `full_idempotence` or `always`, or with `force=true`.") unless ["partial_idempotence", "full_idempotence"].includes?(regenerate)
      true
    end

    private def format_outcome(regen : Bool, format_mismatch : String, path : String,
                               type : String, format : String, regenerate : String) : PluginResult | Bool
      return false if regen || format_mismatch != "regenerate" || regenerate == "never"
      return false if format_matches?(path, type, format)
      return failure("Key has wrong format." \
                     " Will not proceed. To force regeneration, call the module with `generate`" \
                     " set to `partial_idempotence`, `full_idempotence` or `always`, or with `force=true`." \
                     " To convert the key, set `format_mismatch` to `convert`.") unless ["partial_idempotence", "full_idempotence"].includes?(regenerate)
      true
    end

    private def convert_needed?(regen : Bool, existing : Bool, format_mismatch : String,
                                path : String, type : String, format : String) : Bool
      !regen && existing && format_mismatch == "convert" && !format_matches?(path, type, format)
    end

    private def write_key(regen : Bool, convert : Bool, path : String, type : String, size : Int32, # ameba:disable Metrics/CyclomaticComplexity
                          curve : String?, passphrase : String?, cipher : String, format : String) : PluginResult
      check_mode = true?(@params["_ansible_check_mode"]?)
      if check_mode
        # Real generate() skips both the write and its post-write attribute
        # step in check mode; when the destination already exists the
        # file-attribute pass still validates/reports through
        # set_fs_attributes_if_different.
        if File.exists?(path) && File.file?(path)
          begin
            _, failure = apply_attrs_status(path, default_mode: true, check_mode: true)
            return failure if failure
          rescue ex : OwnerLookupFailure
            return file_attr_lookup_failure(path, ex)
          end
        end
        return result(true, path, type, size, curve, nil)
      end

      backup_file = backup(path)
      if regen
        # The cryptography library's own generate-time ValueErrors - Ansible's
        # module body doesn't catch them, so the msg carries the full
        # unhandled-exception chain (live-verified vs 2.19.11 with
        # size: 96).
        if detail = key_size_error(type, size)
          return unhandled_error(detail)
        end
      end
      # Real serializes AFTER generating; a non-"auto" cipher with a
      # passphrase fails there with this exact fail_json msg (bare, no
      # chain prefix).
      encrypt = !cipher.empty? && passphrase && !passphrase.empty?
      if encrypt && cipher != "auto"
        return failure("Cryptography backend can only use \"auto\" for cipher option.")
      end
      effective_passphrase = cipher.empty? ? nil : passphrase
      if error = serialization_error(type, format, effective_passphrase)
        return failure(error)
      end

      # Real write_file applies the destination's file attributes once before
      # atomically moving the new bytes into place (an unwritable mode or
      # missing owner fails before the existing key is replaced).
      begin
        if File.exists?(path) && File.file?(path)
          _, failure = apply_attrs_status(path, default_mode: true, check_mode: false)
          return failure if failure
        end
      rescue ex : OwnerLookupFailure
        return file_attr_lookup_failure(path, ex)
      end

      error = regen ? generate(path, type, size, curve, effective_passphrase, format) : convert_format(path, type, effective_passphrase, format)
      # module.warn rides in the result, so the deprecated-curve warning
      # Ansible emits at generate_private_key time shows on the failure
      # result too (fail_json includes the collected warnings).
      if warning = curve_warning(regen ? curve : nil, type)
        return attach_warning(failure(error), warning) if error
        begin
          _, failure = apply_attrs_status(path, default_mode: true, check_mode: false)
          return attach_warning(failure, warning) if failure
        rescue ex : OwnerLookupFailure
          return attach_warning(file_attr_lookup_failure(path, ex), warning)
        end
        return attach_warning(result(true, path, type, size, curve, backup_file), warning)
      end
      return failure(error) if error
      begin
        _, failure = apply_attrs_status(path, default_mode: true, check_mode: false)
        return failure if failure
      rescue ex : OwnerLookupFailure
        return file_attr_lookup_failure(path, ex)
      end
      result(true, path, type, size, curve, backup_file)
    end

    # cryptography's ValueErrors for key/format combinations it cannot
    # serialize (the module maps them to this fail_json message).
    private def serialization_error(type : String, format : String, passphrase : String?) : String?
      effective = effective_format(type, format)
      if effective == "raw"
        unless EDWARDS_TYPES.includes?(type)
          return "Cryptography backend cannot serialize the private key in the required format \"#{format}\""
        end
        if passphrase && !passphrase.empty?
          return "Cryptography backend cannot serialize the private key in the required format \"#{format}\""
        end
      end
      if format == "pkcs1" && EDWARDS_TYPES.includes?(type)
        return "Cryptography backend cannot serialize the private key in the required format \"#{format}\""
      end
      nil
    end

    # The Ansible module's curve table marks these deprecated and warns at
    # generation time (PrivateKeyBackend.generate_private_key): "Elliptic
    # curves of type X should not be used for new keys!" - only when a
    # key is actually generated, never on an idempotent no-change run or
    # a format conversion.
    DEPRECATED_CURVES = %w[
      secp192r1 sect163k1 sect163r2 sect233k1 sect233r1 sect283k1
      sect283r1 sect409k1 sect409r1 sect571k1 sect571r1
      brainpoolP256r1 brainpoolP384r1 brainpoolP512r1
    ]

    private def curve_warning(curve : String?, type : String) : String?
      return nil unless type == "ECC" && curve && DEPRECATED_CURVES.includes?(curve)
      "Elliptic curves of type #{curve} should not be used for new keys!"
    end

    private def attach_warning(res : PluginResult, warning : String) : PluginResult
      res.extra["warnings"] = JSON.parse([warning].to_json)
      res
    end

    # The "unhandled module exception" result shape Ansible 2.19 produces:
    # the fatal msg carries the full "Task failed: Module failed: <exc>"
    # chain while the error block shows the bare exception text.
    private def unhandled_error(detail : String) : PluginResult
      PluginResult.module_crash(detail)
    end

    # cryptography's generate_private_key size guards (its own ValueError
    # texts - RSA and DSA differ).
    private def key_size_error(type : String, size : Int32) : String?
      case type
      when "RSA"
        return "key_size must be at least 1024-bits." if size < 1024
      when "DSA"
        return "Key size must be 1024, 2048, 3072, or 4096 bits." unless [1024, 2048, 3072, 4096].includes?(size)
      end
      nil
    end

    private def failure(msg : String) : PluginResult
      PluginResult.new(changed: false, failed: true, msg: msg)
    end

    private def result(changed : Bool, path : String, type : String, size : Int32,
                       curve : String?, backup_file : String?) : PluginResult
      extra = {} of String => JSON::Any
      extra["type"] = JSON::Any.new(type)
      extra["size"] = JSON::Any.new(size.to_i64)
      fp = fingerprints(path, type)
      extra["fingerprint"] = fp || JSON::Any.new(nil)
      extra["curve"] = JSON::Any.new(curve) if type == "ECC" && curve
      if true?(@params["return_content"]?)
        extra["privatekey"] = privatekey_content(path)
      end
      extra["diff"] = key_diff(path)
      extra["filename"] = JSON::Any.new(path)
      extra["backup_file"] = JSON::Any.new(backup_file) if backup_file

      res = PluginResult.new(changed: changed, failed: false, msg: "", key_order: SUCCESS_KEY_ORDER)
      extra.each { |k, v| res.extra[k] = v }
      res
    end

    # dump(include_key=True)'s privatekey field: the file's text, or its
    # Base64 form for bare raw key bytes, or None when no key bytes exist
    # (state=absent / check-mode create).
    private def privatekey_content(path : String) : JSON::Any
      return JSON::Any.new(nil) unless File.file?(path)
      if raw_file?(path)
        JSON::Any.new(Base64.strict_encode(read_bytes(path)))
      else
        JSON::Any.new(File.read(path))
      end
    rescue
      JSON::Any.new(nil)
    end

    private def remove(path : String, check_mode : Bool, type : String, size : Int32, curve : String?) : PluginResult
      exists = File.exists?(path)
      backup_file = nil
      if exists && !check_mode
        backup_file = backup(path)
        File.delete(path)
      end

      extra = {} of String => JSON::Any
      extra["type"] = JSON::Any.new(type)
      extra["size"] = JSON::Any.new(size.to_i64)
      extra["fingerprint"] = JSON::Any.new(nil)
      extra["curve"] = JSON::Any.new(curve) if type == "ECC" && curve
      if true?(@params["return_content"]?)
        extra["privatekey"] = JSON::Any.new(nil)
      end
      # remove() drops the existing bytes first (set_existing(None)), so both
      # sides are the empty dict and the callback prints nothing.
      extra["diff"] = JSON::Any.new({
        "before" => empty_key_info,
        "after"  => empty_key_info,
      })
      extra["filename"] = JSON::Any.new(path)
      extra["backup_file"] = JSON::Any.new(backup_file) if backup_file

      res = PluginResult.new(changed: exists, failed: false, msg: "", key_order: SUCCESS_KEY_ORDER)
      extra.each { |k, v| res.extra[k] = v }
      res
    end

    # --- existing-key inspection -------------------------------------

    private def encrypted?(path : String) : Bool
      return false if raw_file?(path)
      head = File.read(path)[0, 200]? || ""
      head.includes?("ENCRYPTED")
    rescue
      false
    end

    # True when the key can be read with exactly the passphrase given -
    # which includes the negative direction: a passphrase supplied for
    # an unencrypted key is a mismatch to the Ansible module too (Python's
    # `cryptography` raises "Password was given but private key is not
    # encrypted"), not a harmless extra.
    private def passphrase_ok?(path : String, passphrase : String?) : Bool
      # Python's None vs "": only None is "no passphrase given"; an empty
      # string is a password and mismatches an unencrypted key.
      if raw_file?(path)
        pkey = Pkey.raw_private(read_bytes(path), @params["type"]? || "RSA")
        return false unless pkey
        Pkey.free_pkey(pkey)
        return passphrase.nil?
      end

      enc = encrypted?(path)
      return false if enc && passphrase.nil?
      return false if !enc && !passphrase.nil?
      # cryptography raises TypeError for an empty password on a key with
      # encryption too ("Password was not given..." style), which the
      # module treats as a mismatch.
      return false if passphrase && passphrase.empty?
      read_key(path, passphrase) != nil
    end

    private def read_key(path : String, passphrase : String?) : Pointer(Void)?
      Pkey.load(File.read(path), passphrase)
    rescue
      nil
    end

    private def size_and_type_match?(path : String, passphrase : String?, type : String,
                                     size : Int32, curve : String?) : Bool
      # A `format: raw` key on disk is bare key material - no PEM, no
      # DER, nothing that can be parsed back and nothing that records its
      # own type. All that can be checked is that its length is the one
      # this type produces, which is what the Ansible module effectively
      # does too (it loads the bytes AS the configured type).
      if raw_file?(path)
        return false unless EDWARDS_TYPES.includes?(type)
        return File.size(path) == raw_size(type)
      end

      pkey = read_key(path, passphrase)
      return false unless pkey
      info = Pkey.info(pkey)
      Pkey.free_pkey(pkey)
      case type
      when "RSA"
        info.base_nid == NID_RSA && info.bits == size
      when "DSA"
        info.base_nid == NID_DSA && info.bits == size
      when "ECC"
        openssl_curve = CURVE_ALIASES[curve]? || curve
        info.base_nid == NID_EC && info.curve_sn == openssl_curve
      when "Ed25519", "Ed448", "X25519", "X448"
        info.base_nid == TYPE_NIDS[type]?
      else
        false
      end
    end

    # The format a NEW key of this type would be written in when the
    # user asked for `auto`/`auto_ignore` - PrivateKeyBackend#
    # _get_effective_format: pkcs8 for the Edwards/montgomery curves
    # (they have no traditional serialization), pkcs1 for everything
    # else.
    private def effective_format(type : String, format : String) : String
      return format unless format == "auto" || format == "auto_ignore"
      EDWARDS_TYPES.includes?(type) ? "pkcs8" : "pkcs1"
    end

    # True when the file is not PEM - i.e. raw key material. Read as
    # bytes, never as a String: raw key material is not valid UTF-8, and
    # File.read raises on it (which previously fell into the rescue
    # below and reported "format does not match", regenerating a
    # perfectly good raw key on every single run).
    private def raw_file?(path : String) : Bool
      return false unless File.exists?(path)
      marker = "-----BEGIN".to_slice
      header = File.open(path) do |file|
        buffer = Bytes.new(marker.size)
        read = file.read(buffer)
        buffer[0, read]
      end
      header != marker
    rescue
      false
    end

    private def raw_size(type : String) : Int32
      case type
      when "Ed448" then 57
      when "X448"  then 56
      else              32
      end
    end

    private def format_matches?(path : String, type : String, format : String) : Bool
      # auto_ignore deliberately accepts whatever is already on disk -
      # this is the DEFAULT, so an existing key is never regenerated for
      # its format alone unless the user asked for a specific one.
      return true if format == "auto_ignore"

      wanted = effective_format(type, format)
      return raw_file?(path) if wanted == "raw"

      head = (File.read(path)[0, 100]? || "").lines.first? || ""
      pem_head_matches?(head, wanted)
    rescue
      false
    end

    private def pem_head_matches?(head : String, wanted : String) : Bool
      case wanted
      when "pkcs8"
        head.includes?("BEGIN PRIVATE KEY") || head.includes?("BEGIN ENCRYPTED PRIVATE KEY")
      when "pkcs1"
        head.includes?("BEGIN RSA PRIVATE KEY") || head.includes?("BEGIN EC PRIVATE KEY") ||
          head.includes?("BEGIN DSA PRIVATE KEY")
      else
        true
      end
    end

    # --- generation ---------------------------------------------------

    # The "auto" cipher - the only one the Ansible module's cryptography
    # backend accepts, and the only one this native path ever applies -
    # is AES-256-CBC, already handled inside the libcrypto helper.

    # Every temporary file below is created NEXT TO the destination, not
    # in /tmp: the final step is a rename, which only works within one
    # filesystem, and key material must never be written somewhere with
    # weaker permissions than the destination directory. The file is
    # pre-created 0600 and openssl told to write into it (`-out`
    # truncates, it does not re-create), so the key is never briefly
    # world-readable.
    private def secure_tempfile(near : String, prefix : String) : String
      # An empty destination (explicit YAML null path) has no directory;
      # Ansible's write_file stages in the system tempdir and then fails
      # replacing the cwd, so mirror that temp placement.
      path =
        if near.empty?
          File.tempname(".ansible_tmp")
        else
          File.tempname(prefix, dir: File.dirname(near))
        end
      File.write(path, "")
      File.chmod(path, 0o600)
      path
    end

    private def generate(path : String, type : String, size : Int32, curve : String?,
                         passphrase : String?, format : String) : String?
      pkey = Pkey.generate(type, size, curve_nid(curve))
      unless pkey
        return "value of type must be one of: DSA, ECC, Ed25519, Ed448, RSA, X25519, X448, got: #{type}" unless TYPE_NIDS[type]?
        return "key generation failed for type #{type}"
      end
      tmp = secure_tempfile(path, "privatekey-out")
      begin
        if error = write_serialized(pkey, tmp, type, passphrase, effective_format(type, format))
          return error
        end
        File.rename(tmp, path)
        nil
      rescue ex : File::Error
        raise ex unless path.empty?
        "Error while writing result: Could not replace '#{Dir.current}' with b'#{tmp}'."
      ensure
        File.delete(tmp) if File.exists?(tmp)
        Pkey.free_pkey(pkey)
      end
    end

    private def curve_nid(curve : String?) : Int32
      return 0 unless curve
      openssl_curve = CURVE_ALIASES[curve]? || curve
      LibCrypto.obj_sn2nid(openssl_curve.to_unsafe)
    end

    # Writes *pkey* out to *dest* (a pre-created 0600 temporary next to
    # the destination) in the requested format, encrypting when a
    # passphrase is set.
    private def write_serialized(pkey : Pointer(Void), dest : String, type : String,
                                 passphrase : String?, format : String) : String?
      if format == "raw"
        return write_raw(pkey, dest, type)
      end

      pem = Pkey.serialize_pem(pkey, type, format, passphrase)
      return "key serialization failed" unless pem
      File.write(dest, pem)
      nil
    end

    # `format: raw` for the Edwards/montgomery types: the bare key
    # bytes, no PEM, no DER wrapper. They are the tail of the PKCS#8
    # DER encoding (a fixed-size header followed by the key itself), so
    # slicing that off reproduces `private_bytes(Encoding.Raw)` exactly
    # - verified byte-for-byte against the Ansible module's output.
    private def write_raw(pkey : Pointer(Void), dest : String, type : String) : String?
      return "format: raw is only supported for Ed25519, Ed448, X25519 and X448 keys" unless EDWARDS_TYPES.includes?(type)

      der = Pkey.pkcs8_der(pkey)
      return "key serialization failed" unless der
      size = raw_size(type)
      return "unexpected DER length #{der.size} for a #{type} key" if der.size < size
      File.write(dest, der[der.size - size, size])
      nil
    end

    private def convert_format(path : String, type : String, passphrase : String?,
                               format : String) : String?
      pkey =
        if raw_file?(path)
          Pkey.raw_private(read_bytes(path), type)
        else
          read_key(path, passphrase)
        end
      return "Unable to read the key. The key is protected with a another passphrase / no passphrase or broken." unless pkey
      tmp = secure_tempfile(path, "privatekey-out")
      begin
        if error = write_serialized(pkey, tmp, type, passphrase, effective_format(type, format))
          return error
        end
        File.rename(tmp, path)
        nil
      rescue ex : File::Error
        raise ex unless path.empty?
        "Error while writing result: Could not replace '#{Dir.current}' with b'#{tmp}'."
      ensure
        File.delete(tmp) if File.exists?(tmp)
        Pkey.free_pkey(pkey)
      end
    end

    # --- reporting ----------------------------------------------------

    # The result's `diff`, which the Ansible module builds in every success
    # path (PrivateKeyBackend#dump) and its callback prints whenever
    # --diff is on: `before` is the destination's key facts as the module
    # read them at construction time, `after` the facts of the key
    # material it leaves behind. Both sides being equal is what makes a
    # no-op run print no diff at all, so the two sides are computed the
    # same way and only differ when the file's key actually changed.
    private def key_diff(path : String) : JSON::Any
      before = @before_info || key_info_file(path)
      JSON::Any.new({
        "before" => before,
        "after"  => key_info_file(path),
      })
    end

    private def empty_key_info : JSON::Any
      JSON::Any.new({} of String => JSON::Any)
    end

    private def key_info_file(path : String) : JSON::Any
      return empty_key_info unless File.file?(path)
      key_info(File.read(path).to_slice)
    rescue
      empty_key_info
    end

    # PrivateKeyBackend#_get_info: get_privatekey_info with
    # return_private_key_data false and prefer_one_fingerprint true. Key
    # material it cannot parse keeps only the two parse fields - that is
    # the side kpg's read-only fixture shows, since the file there holds
    # plain text rather than a key (issue #2362).
    private def key_info(data : Bytes) : JSON::Any
      info = {} of String => JSON::Any
      info["can_parse_key"] = JSON::Any.new(false)
      info["key_is_consistent"] = JSON::Any.new(nil)
      pkey, _failure = Pkey.load_checked(data, @params["passphrase"]?)
      return JSON::Any.new(info) unless pkey
      begin
        info["can_parse_key"] = JSON::Any.new(true)
        if pem = Pkey.public_pem(pkey)
          info["public_key"] = JSON::Any.new(String.new(pem))
        end
        if der = Pkey.public_der(pkey)
          # prefer_one_fingerprint stops at the first preferred algorithm,
          # and sha256 is always available, so this dict holds one entry.
          digests = {} of String => JSON::Any
          if sha256 = colon_digest(der, "SHA256")
            digests["sha256"] = JSON::Any.new(sha256)
          end
          info["public_key_fingerprints"] = JSON::Any.new(digests)
        end
        key_type, public_data = key_classification(data)
        info["type"] = JSON::Any.new(key_type)
        info["public_data"] = JSON::Any.new(public_data)
      ensure
        Pkey.free_pkey(pkey)
      end
      JSON::Any.new(info)
    end

    private def colon_digest(data : Bytes, algorithm : String) : String?
      digest = OpenSSL::Digest.new(algorithm)
      digest.update(data)
      digest.final.to_slice.map(&.to_s(16).rjust(2, '0')).join(":")
    rescue
      nil
    end

    # The key's numeric components only exist as openssl's `-text` output
    # (the same walk openssl_privatekey_info does); the key bytes go in on
    # stdin, so no copy of the key material is ever staged on disk for it.
    private def key_classification(data : Bytes) : Tuple(String, Hash(String, JSON::Any))
      text = key_text(data)
      return {"unknown", {} of String => JSON::Any} unless text
      X509CertInfo.classify_public_key(text)
    end

    private def key_text(data : Bytes) : String?
      passphrase = @params["passphrase"]?
      args = ["pkey", "-noout", "-text"]
      args.concat(["-passin", "pass:#{passphrase}"]) if passphrase && !passphrase.empty?
      stdout_io = IO::Memory.new
      status = Process.run("openssl", args, input: IO::Memory.new(data),
        output: stdout_io, error: IO::Memory.new)
      status.success? ? stdout_io.to_s : nil
    rescue
      nil
    end

    # The Ansible module fingerprints the PUBLIC key's DER
    # (SubjectPublicKeyInfo), colon-separated lowercase hex, over every
    # hashlib algorithm it can - verified: sha256 here equals the
    # module's own `fingerprint.sha256` for the same key. The dict is the
    # same Python-set order X509CertInfo.fingerprints reproduces.
    private def fingerprints(path : String, type : String) : JSON::Any?
      return nil unless File.file?(path)
      loaded =
        if raw_file?(path)
          Pkey.raw_private(read_bytes(path), type)
        else
          read_key(path, @params["passphrase"]?)
        end
      return nil unless loaded
      begin
        der = Pkey.public_der(loaded)
        return nil unless der
        X509CertInfo.fingerprints_any(der)
      ensure
        Pkey.free_pkey(loaded)
      end
    rescue
      nil
    end

    # Raw key material is binary; read it without decoding to UTF-8.
    private def read_bytes(path : String) : Bytes
      buf = Bytes.new(File.size(path))
      File.open(path, "rb") { |file| file.read_fully(buf) }
      buf
    end

    # basic.py's set_fs_attributes_if_different: owner, then group, then
    # mode (numeric or symbolic, with the module's own invalid-mode
    # fail_json shape). In check mode nothing is mutated; only the
    # would-change verdict is returned.
    private def apply_attrs_status(path : String, default_mode : Bool, check_mode : Bool) : {Bool, PluginResult?} # ameba:disable Metrics/CyclomaticComplexity
      return {false, nil} unless File.file?(path)
      before = File.info(path)
      owner = file_attr_param("owner")
      group = file_attr_param("group")
      uid = owner ? resolve_owner_uid(owner) : -1
      gid = group ? resolve_group_gid(group) : -1
      mode = file_attr_param("mode")
      # "It will have 0600 mode if mode is not explicitly set" - the
      # module's own documented default for this file, not the umask.
      mode = "0600" if mode.nil? && default_mode
      numeric = mode && mode.matches?(/\A0?[0-7]{1,4}\z/) ? mode.to_i(8) : nil
      current_bits = before.permissions.value.to_i & 0o7777

      if mode && numeric.nil?
        if clause = invalid_symbolic_clause(mode)
          return {false, invalid_mode_failure(path, clause)}
        end
      end
      target_bits = mode ? (numeric || resolve_symbolic_mode(current_bits, mode)) : nil

      if check_mode
        changed = false
        changed = true if uid != -1 && before.owner_id.to_i != uid
        changed = true if gid != -1 && before.group_id.to_i != gid
        changed = true if target_bits && current_bits != target_bits
        return {changed, nil}
      end

      if uid != -1 && before.owner_id.to_i != uid
        if failure = chown(path, uid)
          return {false, failure}
        end
      end
      if gid != -1 && before.group_id.to_i != gid
        if failure = chgrp(path, gid)
          return {false, failure}
        end
      end
      if target_bits && current_bits != target_bits
        chmod(path, target_bits)
      end
      after = File.info(path)
      {before.owner_id != after.owner_id || before.group_id != after.group_id ||
        before.permissions != after.permissions, nil}
    rescue File::Error
      {false, nil}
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

    private def invalid_mode_failure(path : String, clause : String) : PluginResult
      result = PluginResult.new(changed: false, failed: true,
        msg: "mode must be in octal or symbolic form", path: path)
      result.extra["details"] = JSON::Any.new("bad symbolic permission for mode: #{clause}")
      add_path_info(result, path)
      result
    end

    # Ansible's backup_local: "<path>.<pid>.<YYYY-MM-DD@HH:MM:SS>~"
    private def backup(path : String) : String?
      return nil unless true?(@params["backup"]?)
      return nil unless File.exists?(path)
      dest = "#{path}.#{PluginInvocation.serial}.#{Time.local.to_s("%Y-%m-%d@%H:%M:%S")}~"
      File.copy(path, dest)
      dest
    end
  end
end

# Plugin entry point
input = STDIN.gets_to_end
config = JSON.parse(input)

plugin = Krikri::OpensslPrivatekeyPlugin.new(config)
plugin.run
