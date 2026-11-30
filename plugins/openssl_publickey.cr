#!/usr/bin/env crystal

require "base64"
require "json"
require "../src/krikri/base_plugin"
require "../src/krikri/plugin_helpers/ansible_arg_validation"
require "../src/krikri/plugin_helpers/openssl_pkey"
require "../src/krikri/plugin_helpers/x509_cert_info"

module Krikri
  # openssl_publickey plugin (community.crypto.openssl_publickey) -
  # derives a public key from a private key and writes it to `path:`.
  #
  # Behavior matched against the Ansible module (community.crypto 3.1.1):
  #
  #   * formats: PEM (default, SubjectPublicKeyInfo) and OpenSSH (the
  #     `ssh-keygen -y` single line, comment stripped)
  #   * idempotency: the desired public key is derived from the private
  #     key and compared against the file's current content (the real
  #     module re-serializes both sides canonically; a normalized text
  #     comparison here settles the same way)
  #   * state: absent removes the file (with backup)
  #   * result: privatekey (the private key path), filename, format,
  #     fingerprint (all algorithms, of the DER public key),
  #     backup_file, publickey (with return_content), diff before/after
  #     with the openssl_publickey_info-style info the real diff carries
  #
  # A passphrase-protected key works through both openssl and
  # ssh-keygen's own passphrase flags.
  class OpensslPublickeyPlugin < BasePlugin
    include PluginHelpers::AnsibleArgValidation

    Pkey = PluginHelpers::Pkey

    # Live-verified against ansible-core 2.19.11 (community.crypto
    # 3.1.1) via `{{ r | to_json }}` dumps, identical on changed,
    # unchanged, check-mode and state=absent runs. Variant positions
    # confirmed live: backup_file after fingerprint, publickey (with
    # return_content) after backup_file, before diff; ansible_facts is
    # controller-added and warnings trails last.
    SUCCESS_KEY_ORDER = %w[
      privatekey filename format changed fingerprint backup_file publickey
      diff ansible_facts failed warnings
    ]

    # The Ansible module's argument_spec plus the file-common args its
    # add_file_common_args=True injects (the only alias is
    # attributes->attr).
    SPEC = {
      "state"                 => [] of String,
      "force"                 => [] of String,
      "path"                  => [] of String,
      "privatekey_path"       => [] of String,
      "privatekey_content"    => [] of String,
      "format"                => [] of String,
      "privatekey_passphrase" => [] of String,
      "backup"                => [] of String,
      "select_crypto_backend" => [] of String,
      "return_content"        => [] of String,
      "mode"                  => [] of String,
      "owner"                 => [] of String,
      "group"                 => [] of String,
      "seuser"                => [] of String,
      "serole"                => [] of String,
      "selevel"               => [] of String,
      "setype"                => [] of String,
      "attributes"            => ["attr"],
      "unsafe_writes"         => [] of String,
    }

    def execute : PluginResult
      if err = validate_arguments
        return err
      end

      path = expand_tilde(@params["path"])
      state = @params["state"]? || "present"
      check_mode = true?(@params["_ansible_check_mode"]?)

      return remove(path, check_mode) if state == "absent"

      privatekey_path = @params["privatekey_path"]?.try { |value| expand_tilde(value) }
      privatekey_content = @params["privatekey_content"]?
      if privatekey_path.nil? && privatekey_content.nil?
        return failure("state is present but any of the following are missing: privatekey_path, privatekey_content")
      end
      if privatekey_path && privatekey_content
        return failure("parameters are mutually exclusive: privatekey_path|privatekey_content")
      end
      base_dir = File.dirname(path)
      return failure("The directory #{base_dir} does not exist or the file is not a directory") unless Dir.exists?(base_dir)

      format = @params["format"]? || "PEM"
      return failure("value of format must be one of: OpenSSH, PEM, got: #{format}") unless ["OpenSSH", "PEM"].includes?(format)

      # Ansible's check-mode branch exits before generate(), so a private
      # key that does not exist yet is just a difference to report, never
      # an error (kpg #1317).
      if check_mode
        return check_present(path, format, privatekey_path, privatekey_content)
      end

      if privatekey_path
        return failure("The private key #{privatekey_path} does not exist") unless File.exists?(privatekey_path)
      end

      desired, load_error = derive(path, format, privatekey_path, privatekey_content)
      return failure(load_error) if load_error
      return failure("Unable to derive a public key from the private key (wrong passphrase?)") unless desired

      changed = true?(@params["force"]?) || !File.exists?(path) || !same_key(File.read(path), desired, format)

      if changed
        backup_file = backup(path)
        File.write(path, desired)
        # Public key material - 0644-by-umask like the Ansible module's
        # write_file default, not the 0600 a private key gets.
        File.chmod(path, 0o666 & ~current_umask) unless @params["mode"]?
        apply_owner_group_mode(path, @params["owner"]?, @params["group"]?, @params["mode"]?)
        return result(true, path, privatekey_path, format, backup_file, desired)
      end

      attrs_changed = apply_attrs(path)
      result(attrs_changed, path, privatekey_path, format, nil, desired)
    end

    private def failure(msg : String) : PluginResult
      PluginResult.new(changed: false, failed: true, msg: msg)
    end

    # AnsibleModule validation order (ArgumentSpecValidator.validate):
    # required -> types (spec declaration order) -> choices -> required_if
    # -> mutually_exclusive -> unsupported (deferred last).
    private def validate_arguments : PluginResult?
      return missing_required_error(["path"]) unless @params["path"]?

      %w[force backup return_content unsafe_writes].each do |param|
        if raw = @params[param]?
          return bool_type_error(param, raw) unless bool_convertible?(raw)
        end
      end

      {"state"                 => %w[present absent],
       "format"                => %w[OpenSSH PEM],
       "select_crypto_backend" => %w[auto cryptography]}.each do |param, allowed|
        if value = @params[param]?
          unless allowed.includes?(value)
            return choices_error(param, allowed, value)
          end
        end
      end

      if (@params["state"]? || "present") == "present" &&
         !@params["privatekey_path"]? && !@params["privatekey_content"]?
        return failure("state is present but any of the following are missing: privatekey_path, privatekey_content")
      end

      if @params["privatekey_path"]? && @params["privatekey_content"]?
        return failure("parameters are mutually exclusive: privatekey_path|privatekey_content")
      end

      unsupported = unsupported_param_keys(@params, SPEC)
      unless unsupported.empty?
        return unsupported_params_error("community.crypto.openssl_publickey", unsupported, SPEC)
      end
      nil
    end

    private def remove(path : String, check_mode : Bool) : PluginResult
      exists = File.exists?(path)
      backup_file = nil
      if exists && !check_mode
        backup_file = backup(path)
        File.delete(path)
      end
      res = PluginResult.new(changed: exists, failed: false, msg: "", key_order: SUCCESS_KEY_ORDER)
      res.extra["filename"] = JSON::Any.new(path)
      res.extra["backup_file"] = JSON::Any.new(backup_file) if backup_file
      res
    end

    # Ansible's check-mode branch (`PublicKey.check()`) looks at the file
    # that is there right now and never writes or derives a key that does
    # not exist (a missing private key makes `_check_privatekey` return
    # False, i.e. changed). Only when both the public key file and the
    # private key are present does it derive and compare, and a bad
    # passphrase is still an error there. PublicKey.dump() runs before
    # check(), so the registered result carries construction-time empty
    # fingerprint/diff and the current file content (kpg #1633).
    private def check_present(path : String, format : String, privatekey_path : String?,
                              privatekey_content : String?) : PluginResult
      changed = true?(@params["force"]?)
      if !changed && !File.exists?(path)
        changed = true
      elsif !changed && privatekey_path && !File.exists?(privatekey_path)
        changed = true
      elsif !changed
        existing = begin
          File.read(path)
        rescue
          nil
        end
        # `_check_privatekey` bails out with False (a plain change) as soon
        # as the file on disk is not a public key in the requested format,
        # BEFORE `_create_publickey` loads the private key. Deriving first
        # turned a broken private key into a task failure where real only
        # reports changed (#1634).
        if existing.nil? || !parsable_public_key?(existing, format)
          changed = true
        else
          desired, load_error = derive(path, format, privatekey_path, privatekey_content)
          return failure(load_error) if load_error
          changed = desired.nil? || !same_key(existing, desired, format)
        end
      end
      check_result(changed, path, privatekey_path, format)
    end

    # PublicKey.dump() in check mode: the empty fingerprint/diff from
    # construction and the current file content (null when it is missing),
    # with the key order the module's dict has.
    private def check_result(changed : Bool, path : String, privatekey_path : String?,
                             format : String) : PluginResult
      res = PluginResult.new(changed: changed, failed: false, msg: "", key_order: SUCCESS_KEY_ORDER)
      res.extra["privatekey"] = JSON::Any.new(privatekey_path) if privatekey_path
      res.extra["filename"] = JSON::Any.new(path)
      res.extra["format"] = JSON::Any.new(format)
      res.extra["fingerprint"] = JSON::Any.new({} of String => JSON::Any)
      if true?(@params["return_content"]?)
        content = begin
          File.read(path)
        rescue
          nil
        end
        res.extra["publickey"] = JSON::Any.new(content)
      end
      res.diff = JSON::Any.new({
        "before" => JSON::Any.new({} of String => JSON::Any),
        "after"  => JSON::Any.new({} of String => JSON::Any),
      } of String => JSON::Any)
      res
    end

    private def parsable_public_key?(content : String, format : String) : Bool
      return openssh_public_key?(content) if format == "OpenSSH"

      pkey = Pkey.load_public(content)
      return false unless pkey
      Pkey.free_pkey(pkey)
      true
    end

    # cryptography's `load_ssh_public_key`: "<type> <base64>[ comment]",
    # where the blob starts with an SSH string naming the same type.
    private def openssh_public_key?(content : String) : Bool
      line = content.lines.find { |candidate| !candidate.strip.empty? }
      return false unless line
      parts = line.strip.split(' ', remove_empty: true)
      return false if parts.size < 2
      blob = begin
        Base64.decode(parts[1])
      rescue
        return false
      end
      return false if blob.size < 4
      length = (blob[0].to_i << 24) | (blob[1].to_i << 16) | (blob[2].to_i << 8) | blob[3].to_i
      return false if length < 0 || blob.size < 4 + length
      String.new(blob[4, length]) == parts[0]
    end

    # Loads the private key through libcrypto (what the Ansible module's
    # `cryptography` backend does - same library, same failure text) and
    # derives the public key from it. Returns {desired, failure_message}:
    # the failure message is byte-for-byte the Ansible module's
    # OpenSSLBadPassphraseError text when the key cannot be parsed.
    #
    # For `format: OpenSSH` the ssh-keygen CLI is still the serializer
    # (openssh-client ships in every krikri target); the key is loaded
    # natively FIRST either way, so the parse failures match real before
    # any CLI is touched.
    private def derive(path : String, format : String, privatekey_path : String?,
                       privatekey_content : String?) : {String?, String?}
      key_text, read_error = source_text(privatekey_path, privatekey_content)
      return {nil, read_error} if key_text.nil?

      pkey, failure = Pkey.load_checked(key_text, @params["privatekey_passphrase"]?)
      return {nil, failure.message} if failure
      return {nil, DERIVE_FAILED} unless pkey

      @fingerprint_der = Pkey.public_der(pkey)
      begin
        case format
        when "OpenSSH"
          # ssh-keygen needs the key on disk; a content-sourced key is
          # staged to a temp file first (both formats read from a file).
          key_file = privatekey_path
          if key_file.nil?
            staged = stage(key_text)
            return {nil, DERIVE_FAILED} unless staged
            key_file = staged
          end
          args = ["-y", "-f", key_file]
          args.concat(["-P", @params["privatekey_passphrase"]]) if @params["privatekey_passphrase"]?
          stdout_io = IO::Memory.new
          err = IO::Memory.new
          status = Process.run("ssh-keygen", args, output: stdout_io, error: err)
          return {nil, DERIVE_FAILED} unless status.success?
          {stdout_io.to_s.strip + "\n", nil}
        else
          pem = Pkey.public_pem(pkey)
          pem ? {String.new(pem), nil} : {nil, DERIVE_FAILED}
        end
      ensure
        Pkey.free_pkey(pkey)
        cleanup_staged
      end
    end

    private DERIVE_FAILED = "Unable to derive a public key from the private key (wrong passphrase?)"

    private def source_text(privatekey_path : String?, privatekey_content : String?) : {String?, String?}
      return {privatekey_content, nil} if privatekey_content
      return {nil, "privatekey_path or privatekey_content is required"} unless privatekey_path
      begin
        {File.read(privatekey_path), nil}
      rescue ex
        {nil, ex.message}
      end
    end

    @staged = [] of String

    private def stage(content : String) : String?
      tmp = File.tempname("pubkeygen")
      File.write(tmp, content)
      @staged << tmp
      tmp
    end

    private def cleanup_staged
      @staged.each do |tmp|
        File.delete(tmp) if File.exists?(tmp)
      end
      @staged.clear
    end

    # Both sides are canonicalized line-by-line, so a key stored with
    # different line endings or trailing whitespace still compares
    # equal to the freshly derived one.
    private def same_key(existing : String, desired : String, format : String) : Bool
      normalize(existing) == normalize(desired)
    end

    private def normalize(text : String) : String
      text.lines.map(&.strip).reject(&.empty?).join("\n")
    end

    private def current_umask : UInt32
      mask = LibC.umask(0o022_u32)
      LibC.umask(mask)
      mask.to_u32
    end

    private def apply_attrs(path : String) : Bool
      return false unless File.exists?(path)
      before = File.info(path).permissions.value
      apply_owner_group_mode(path, @params["owner"]?, @params["group"]?, @params["mode"]?)
      File.info(path).permissions.value != before
    rescue
      false
    end

    private def backup(path : String) : String?
      return nil unless true?(@params["backup"]?)
      return nil unless File.exists?(path)
      dest = "#{path}.#{PluginInvocation.serial}.#{Time.local.to_s("%Y-%m-%d@%H:%M:%S")}~"
      File.copy(path, dest)
      dest
    end

    # The SubjectPublicKeyInfo DER of the loaded private key's public
    # half - the input the Ansible module hashes for its `fingerprint`
    # result (set by #derive, real computes it from the PRIVATE key
    # regardless of the output format).
    @fingerprint_der : Bytes?

    private def result(changed : Bool, path : String, privatekey_path : String?,
                       format : String, backup_file : String?, desired : String?) : PluginResult
      res = PluginResult.new(changed: changed, failed: false, msg: "", key_order: SUCCESS_KEY_ORDER)
      res.extra["privatekey"] = JSON::Any.new(privatekey_path) if privatekey_path
      res.extra["filename"] = JSON::Any.new(path)
      res.extra["format"] = JSON::Any.new(format)
      res.extra["backup_file"] = JSON::Any.new(backup_file) if backup_file
      if der = @fingerprint_der
        res.extra["fingerprint"] = X509CertInfo.fingerprints_any(der)
      end
      if true?(@params["return_content"]?)
        content = if changed
                    desired
                  elsif File.exists?(path)
                    File.read(path)
                  end
        res.extra["publickey"] = JSON::Any.new(content) if content
      end
      res
    end
  end
end

# Plugin entry point
input = STDIN.gets_to_end
config = JSON.parse(input)

plugin = Krikri::OpensslPublickeyPlugin.new(config)
plugin.run
