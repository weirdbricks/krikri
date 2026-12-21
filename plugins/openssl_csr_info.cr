#!/usr/bin/env crystal

require "json"
require "../src/krikri/base_plugin"
require "../src/krikri/plugin_helpers/ansible_arg_validation"
require "../src/krikri/plugin_helpers/x509_cert_info"

module Krikri
  # openssl_csr_info plugin (community.crypto.openssl_csr_info) - reads
  # a PKCS#10 certificate request and reports its facts. Read-only: no
  # path is written, check_mode changes nothing.
  #
  # Backed by the `openssl` CLI through the shared X509CertInfo.parse_csr
  # helper (see its comment for the field-by-field provenance against
  # the Ansible module's own get_info). Params: path (a PEM or DER request
  # file) or content (PEM text), exactly one of the two, matching the
  # Ansible module's required_one_of plus mutually_exclusive pair.
  #
  # public_key_data's modulus goes out as a JSON number even beyond
  # Int64 (sentinel-carried through the controller - see
  # X509CertInfo#json_int). Everything else - including extensions_by_oid (see
  # X509CertInfo.parse_extensions_by_oid) - follows the Ansible module.
  class OpensslCsrInfoPlugin < BasePlugin
    include PluginHelpers::AnsibleArgValidation

    # The Ansible module's argument_spec - no file-common args (no
    # add_file_common_args), no aliases.
    SPEC = {
      "path"                  => [] of String,
      "content"               => [] of String,
      "name_encoding"         => [] of String,
      "select_crypto_backend" => [] of String,
    }

    def execute : PluginResult
      if err = validate_arguments
        return err
      end

      path = @params["path"]?.try { |value| expand_tilde(value) }
      content = @params["content"]?
      # Explicit YAML null arrives as an empty wire string plus the null
      # marker; Python sees None. The module body treats a None content as
      # absent and, with a None path too, fails with its own wording (the
      # argspec required_one_of/mutually_exclusive only looked at keys).
      path = nil if explicit_null_param?("path")
      content = nil if explicit_null_param?("content")

      if content
        raw = content
      elsif path
        raw_or_failure = read_csr_file(path)
        return raw_or_failure if raw_or_failure.is_a?(PluginResult)
        raw = raw_or_failure
      else
        return failure("One of content and path must be provided")
      end

      csr_pem = extract_pem(raw)
      # The module always hands the bytes to cryptography's
      # load_pem_x509_csr (PEM only - a DER file is MalformedFraming, not
      # auto-detected), and reports its ValueError text on failure.
      return failure(X509CertInfo.csr_load_error(raw)) unless csr_pem

      name_encoding = @params["name_encoding"]? || "ignore"
      info = X509CertInfo.csr_info_ordered(csr_pem, name_encoding)
      return failure(X509CertInfo.csr_load_error(raw)) unless info

      valid = info["signature_valid"]?.try(&.as_bool?)
      if valid == false
        res = PluginResult.new(changed: false, failed: true,
          msg: "CSR signature is invalid!",
          key_order: ["changed", "failed", "exception", "msg"] + X509CertInfo::CSR_INFO_KEY_ORDER)
        info.each { |key, value| res.extra[key] = value }
        return res
      end

      # Real get_info() returns ONLY the info keys - no changed/msg on the
      # wire; the controller backfills failed: false and changed: false
      # after them, in that order.
      res = PluginResult.new(changed: false, failed: false, omit_changed: true,
        key_order: X509CertInfo::CSR_INFO_KEY_ORDER)
      info.each do |key, value|
        res.extra[key] = value
      end
      res
    end

    # Python's open() raises the OSError itself (a directory included), and
    # the module's fail_json reports str(e): "[Errno N] ...: '<path>'".
    private def read_csr_file(path : String) : String | PluginResult
      return read_failure(path, 21, "Is a directory") if File.directory?(path)
      begin
        File.read(path)
      rescue ex : File::Error
        if errno = ex.os_error
          read_failure(path, errno.value.to_i32, errno.message)
        else
          read_failure(path, 2, "No such file or directory")
        end
      end
    end

    private def read_failure(path : String, errno : Int32, reason : String) : PluginResult
      failure("Error while reading CSR file from disk: [Errno #{errno}] #{reason}: '#{path}'")
    end

    # AnsibleModule validation order (ArgumentSpecValidator.validate):
    # required_one_of -> types -> choices -> mutually_exclusive ->
    # unsupported (deferred last). Types are all str/path here, nothing
    # to convert.
    private def validate_arguments : PluginResult?
      if @params["path"]?.nil? && @params["content"]?.nil?
        return failure("one of the following is required: path, content")
      end

      {"name_encoding"         => %w[ignore idna unicode],
       "select_crypto_backend" => %w[auto cryptography]}.each do |param, allowed|
        if value = @params[param]?
          unless allowed.includes?(value)
            return choices_error(param, allowed, value)
          end
        end
      end

      if @params["path"]? && @params["content"]?
        return failure("parameters are mutually exclusive: path|content")
      end

      unsupported = unsupported_param_keys(@params, SPEC)
      unless unsupported.empty?
        return unsupported_params_error("community.crypto.openssl_csr_info", unsupported, SPEC)
      end
      nil
    end

    private def failure(msg : String) : PluginResult
      PluginResult.new(changed: false, failed: true, msg: msg)
    end

    # A PEM file may hold the request among other blocks; the real
    # module reads the first certificate request.
    private def extract_pem(raw : String) : String?
      start = raw.index("-----BEGIN CERTIFICATE REQUEST-----")
      return nil unless start
      stop = raw.index("-----END CERTIFICATE REQUEST-----", start)
      return nil unless stop
      raw[start..stop + "-----END CERTIFICATE REQUEST-----".size - 1] + "\n"
    end
  end
end

# Plugin entry point
input = STDIN.gets_to_end
config = JSON.parse(input)
plugin = Krikri::OpensslCsrInfoPlugin.new(config)
plugin.run
