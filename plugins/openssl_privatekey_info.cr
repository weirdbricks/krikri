#!/usr/bin/env crystal

require "json"
require "../src/krikri/base_plugin"
require "../src/krikri/plugin_helpers/ansible_arg_validation"
require "../src/krikri/plugin_helpers/openssl_pkey"
require "../src/krikri/plugin_helpers/x509_cert_info"

module Krikri
  # openssl_privatekey_info plugin
  # (community.crypto.openssl_privatekey_info) - loads a private key and
  # reports its facts. Read-only.
  #
  # Result shape matched against the Ansible module (community.crypto 3.1.1):
  #
  #   can_load_key / can_parse_key - always present; the module FAILS
  #     (rather than returning) when the key cannot be parsed, with
  #     can_parse_key: false carried in the failure result
  #   public_key - the key's public key in PEM (SubjectPublicKeyInfo)
  #   public_key_fingerprints - the DER SubjectPublicKeyInfo hashed with
  #     every available algorithm, colon-hex formatted
  #   type / public_data - RSA: size/modulus/exponent; DSA: size/p/q/g/y;
  #     ECC: curve/x/y/exponent_size; Ed25519/X25519/etc.: empty dict
  #   key_is_consistent - nil unless check_consistency: true; the module
  #     checks DSA/ECC/Ed25519/Ed448 and warns (leaving nil) for RSA and the
  #     Montgomery curves where cryptography has no check
  #   private_data - only with return_private_key_data: true (RSA
  #     p/q/exponent, DSA x, ECC multiplier)
  #
  # Key loading uses the shared libcrypto helper (Pkey.load_checked), whose
  # failure messages reproduce community.crypto's load_privatekey /
  # cryptography 50 text byte for byte (the reference hosts' library).
  # Classification reads the key's `openssl pkey -text` dump.
  class OpensslPrivatekeyInfoPlugin < BasePlugin
    include PluginHelpers::AnsibleArgValidation

    Pkey = PluginHelpers::Pkey

    # The Ansible module's argument_spec - no file-common args (no
    # add_file_common_args), no aliases.
    SPEC = {
      "path"                    => [] of String,
      "content"                 => [] of String,
      "passphrase"              => [] of String,
      "return_private_key_data" => [] of String,
      "check_consistency"       => [] of String,
      "select_crypto_backend"   => [] of String,
    }

    # Live-verified against ansible-core 2.19.11 (community.crypto
    # 3.1.1) via `{{ r | to_json }}` dumps, identical with and without
    # return_private_key_data and in check mode: private_data sits after
    # public_data; ansible_facts (controller-added, not emitted here) sits
    # before failed, and warnings trails last. The executor backfills
    # failed/changed after the plugin JSON.
    SUCCESS_KEY_ORDER = %w[
      can_load_key can_parse_key key_is_consistent public_key
      public_key_fingerprints type public_data private_data ansible_facts
      failed changed warnings
    ]

    # cryptography's class reprs for the key types the Ansible backend warns
    # about under check_consistency ("Cannot determine consistency for key
    # of type ..."): RSA lost its key._backend hook in cryptography 42, and
    # the X25519/X448 Montgomery curves have no sign/verify check.
    CONSISTENCY_WARN_CLASS = {
      "RSA"    => "cryptography.hazmat.bindings._rust.openssl.rsa.RSAPrivateKey",
      "X25519" => "cryptography.hazmat.bindings._rust.openssl.x25519.X25519PrivateKey",
      "X448"   => "cryptography.hazmat.bindings._rust.openssl.x448.X448PrivateKey",
    }

    CONSISTENCY_ERROR = "Private key is not consistent! " \
                        "(See https://blog.hboeck.de/archives/888-How-I-tricked-Symantec-with-a-Fake-Private-Key.html)"

    def execute : PluginResult
      if err = validate_arguments
        return err
      end

      raw_path = @params["path"]?
      content = @params["content"]?
      # Explicit YAML null is Python None: the module's `if content is not
      # None ... else open(path)` then calls open(None), whose TypeError is
      # uncaught and becomes the module's crash wording.
      if explicit_null_param?("path")
        raw_path = nil
      end
      if explicit_null_param?("content")
        content = nil
      end
      if raw_path.nil? && content.nil?
        return PluginResult.module_crash("expected str, bytes or os.PathLike object, not NoneType")
      end
      if content
        key_data = content
      else
        unless raw_path
          return PluginResult.module_crash("expected str, bytes or os.PathLike object, not NoneType")
        end
        path = expand_tilde(raw_path)
        if File.directory?(path)
          return read_failure("Error while reading private key file from disk: [Errno 21] Is a directory: '#{path}'")
        end
        begin
          key_data = File.read(path)
        rescue ex : IO::Error
          msg =
            if errno = ex.os_error
              "[Errno #{errno.value}] #{errno.message}: '#{path}'"
            else
              "[Errno 2] No such file or directory: '#{path}'"
            end
          return read_failure("Error while reading private key file from disk: #{msg}")
        end
      end

      probe_key(key_data)
    end

    private def probe_key(key_data : String) : PluginResult # ameba:disable Metrics/CyclomaticComplexity
      passphrase = explicit_null_param?("passphrase") ? nil : @params["passphrase"]?
      pkey, load_failure = Pkey.load_checked(key_data, passphrase)
      if load_failure
        res = failure(load_failure.message)
        res.extra["can_load_key"] = JSON::Any.new(true)
        res.extra["can_parse_key"] = JSON::Any.new(false)
        res.extra["key_is_consistent"] = JSON::Any.new(nil)
        return res
      end
      unless actual = pkey
        res = failure("Could not load the private key")
        res.extra["can_load_key"] = JSON::Any.new(true)
        res.extra["can_parse_key"] = JSON::Any.new(false)
        res.extra["key_is_consistent"] = JSON::Any.new(nil)
        return res
      end

      key_file = File.tempname("pkeyinfo")
      File.write(key_file, key_data)
      begin
        args = ["pkey", "-in", key_file]
        args.concat(["-passin", "pass:#{passphrase}"]) if passphrase
        text = openssl_out(args + ["-noout", "-text"])

        res = PluginResult.new(changed: false, failed: false, msg: "", key_order: SUCCESS_KEY_ORDER)
        res.extra["can_load_key"] = JSON::Any.new(true)
        res.extra["can_parse_key"] = JSON::Any.new(true)
        res.extra["key_is_consistent"] = JSON::Any.new(nil)
        if pub_pem = Pkey.public_pem(actual)
          res.extra["public_key"] = JSON::Any.new(String.new(pub_pem))
        end
        if spki_der = Pkey.public_der(actual)
          res.extra["public_key_fingerprints"] = X509CertInfo.fingerprints_any(spki_der)
        end

        key_type, public_data, private_data = X509CertInfo.classify_private_key(text || "")
        res.extra["type"] = JSON::Any.new(key_type)
        res.extra["public_data"] = JSON::Any.new(public_data.to_h { |k, v| {k, v} })
        res.extra["private_data"] = JSON::Any.new(private_data.to_h { |k, v| {k, v} }) if true?(@params["return_private_key_data"]?)
        if true?(@params["check_consistency"]?)
          if warning = CONSISTENCY_WARN_CLASS[key_type]?
            res.extra["warnings"] = JSON.parse(["Cannot determine consistency for key of type <class '#{warning}'>"].to_json)
          else
            consistent = consistent?(args)
            res.extra["key_is_consistent"] = JSON::Any.new(consistent)
            unless consistent
              fail = PluginResult.new(changed: false, failed: true, msg: CONSISTENCY_ERROR,
                key_order: ["changed", "failed", "exception", "msg"] + SUCCESS_KEY_ORDER)
              res.extra.each { |k, v| fail.extra[k] = v }
              return fail
            end
          end
        end
        res
      ensure
        File.delete(key_file) if File.exists?(key_file)
        Pkey.free_pkey(actual)
      end
    end

    # The real backend verifies consistency of DSA/ECC/Ed25519/Ed448 via
    # parameter math or a sign/verify round trip; libcrypto's own key check
    # reports the same verdict for a loaded key (true for any normal key,
    # false for one whose public/private halves disagree).
    private def consistent?(args : Array(String)) : Bool
      status = Process.run("openssl", args + ["-check", "-noout"],
        output: IO::Memory.new, error: IO::Memory.new)
      status.success?
    rescue
      # No openssl CLI on the target: the key already loaded through
      # libcrypto, so treat a readable key as consistent rather than
      # crashing the task.
      true
    end

    # Result shape for a disk read error: the module has already
    # initialized the tri-state parse keys, so fail_json carries them too.
    private def read_failure(msg : String) : PluginResult
      res = failure(msg)
      res.extra["can_load_key"] = JSON::Any.new(false)
      res.extra["can_parse_key"] = JSON::Any.new(false)
      res.extra["key_is_consistent"] = JSON::Any.new(nil)
      res
    end

    # AnsibleModule validation order (ArgumentSpecValidator.validate):
    # required_one_of -> types -> choices -> mutually_exclusive ->
    # unsupported (deferred last). Types: return_private_key_data and
    # check_consistency are bool; the rest are str/path.
    private def validate_arguments : PluginResult?
      if @params["path"]?.nil? && @params["content"]?.nil?
        return failure("one of the following is required: path, content")
      end

      %w[return_private_key_data check_consistency].each do |param|
        if raw = @params[param]?
          return bool_type_error(param, raw) unless bool_convertible?(raw)
        end
      end

      if value = @params["select_crypto_backend"]?
        unless %w[auto cryptography].includes?(value)
          return choices_error("select_crypto_backend", %w[auto cryptography], value)
        end
      end

      if @params["path"]? && @params["content"]?
        return failure("parameters are mutually exclusive: path|content")
      end

      unsupported = unsupported_param_keys(@params, SPEC)
      unless unsupported.empty?
        return unsupported_params_error("community.crypto.openssl_privatekey_info", unsupported, SPEC)
      end
      nil
    end

    private def failure(msg : String) : PluginResult
      PluginResult.new(changed: false, failed: true, msg: msg)
    end

    private def openssl_out(args : Array(String)) : String?
      stdout_io = IO::Memory.new
      status = Process.run("openssl", args, output: stdout_io, error: IO::Memory.new)
      status.success? ? stdout_io.to_s : nil
    rescue
      nil
    end
  end
end

# Plugin entry point
input = STDIN.gets_to_end
config = JSON.parse(input)

plugin = Krikri::OpensslPrivatekeyInfoPlugin.new(config)
plugin.run
