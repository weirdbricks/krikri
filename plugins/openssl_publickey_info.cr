#!/usr/bin/env crystal

require "json"
require "../src/krikri/base_plugin"
require "../src/krikri/plugin_helpers/ansible_arg_validation"
require "../src/krikri/plugin_helpers/x509_cert_info"

module Krikri
  # openssl_publickey_info plugin
  # (community.crypto.openssl_publickey_info) - loads a public key and
  # reports its facts. Read-only: no path is written, check_mode changes
  # nothing.
  #
  # Result shape matched against the Ansible module (community.crypto
  # 3.1.1, publickey_info.py's get_info):
  #
  #   fingerprints - the DER SubjectPublicKeyInfo hashed with every
  #     available algorithm, colon-hex formatted (the Ansible module names
  #     this field `fingerprints`, NOT `public_key_fingerprints` as the
  #     csr_info/certificate_info variants do)
  #   type - RSA / DSA / ECC / Ed25519 / X25519 / Ed448 / X448, or
  #     "unknown (...)"
  #   public_data - RSA: size/modulus/exponent; ECC:
  #     curve/x/y/exponent_size; Ed*/X*: empty dict; DSA: size/p/q/g/y
  #
  # On failure the Ansible module carries can_load_key/can_parse_key/
  # key_is_consistent in the failure result (all three false/None for a
  # read or parse error - the module only ever reports consistency for
  # private keys, never for this one).
  #
  # Big integers go out as JSON numbers even beyond Int64 (sentinel-
  # carried through the controller - see X509CertInfo.json_int).
  class OpensslPublickeyInfoPlugin < BasePlugin
    include PluginHelpers::AnsibleArgValidation

    # The Ansible module's argument_spec - no file-common args (no
    # add_file_common_args), no aliases.
    SPEC = {
      "path"                  => [] of String,
      "content"               => [] of String,
      "select_crypto_backend" => [] of String,
    }

    # Live-verified against ansible-core 2.19.11 (community.crypto
    # 3.1.1) via `{{ r | to_json }}` dump on a PEM public-key file; the
    # module is read-only so check mode changes nothing. The executor
    # backfills failed/changed after the plugin JSON; real puts both
    # after the module keys.
    SUCCESS_KEY_ORDER = %w[
      can_load_key can_parse_key key_is_consistent fingerprints type
      public_data failed changed
    ]

    # support.py's load_publickey hands the bytes to cryptography's
    # load_pem_public_key, whose ValueError text is what fail_json carries.
    # That loader - unlike `openssl pkey -pubin` - reads ONE PEM block (the
    # first) and only these two tags, so a DER file, an OpenSSH key, a
    # certificate or a private key is a LOAD error here even though openssl
    # would extract a public key from it.
    PUBLIC_KEY_TAGS = ["PUBLIC KEY", "RSA PUBLIC KEY"]

    # cryptography 50's `From<pem::PemError>` wrapper: the Rust `pem` crate's
    # error Debug repr is appended to this fixed text.
    PEM_LOAD_HEADER = "Unable to load PEM file. See https://cryptography.io/en/latest/faq/#why-can-t-i-import-my-pem-file for more details."

    # `x509::find_in_pem`'s no-match message: the PEM parses but holds no
    # block with a public-key tag.
    NO_PUBLIC_KEY_DELIMITERS = "Valid PEM but no BEGIN PUBLIC KEY/END PUBLIC KEY delimiters. Are you sure this is a public key?"

    # The module's text for a well-framed public key block that does not
    # deserialize; asn1_details appends the " Details: ASN.1 parsing error:"
    # tail for everything its outer-frame walk can see.
    COULD_NOT_DESERIALIZE = "Could not deserialize key data. The data may be in an incorrect format, it may be encrypted with an unsupported algorithm, or it may be an unsupported key type (e.g. EC curves with explicit parameters)."

    def execute : PluginResult
      if err = validate_arguments
        return err
      end

      path = @params["path"]?.try { |value| expand_tilde(value) }
      content = @params["content"]?

      if path.nil? == content.nil?
        return failure("parameters are mutually exclusive: path|content")
      end

      if path
        # The module opens the file itself, so the OSError's own text is what
        # the user sees: a directory and an unreadable file are not "No such
        # file or directory".
        begin
          key_data = File.read(path)
        rescue ex : IO::Error
          # A directory opens fine and fails on the read, which surfaces as a
          # plain IO::Error rather than a File::Error.
          return failure("Error while reading public key file from disk: #{os_error_text(path, ex)}")
        end
        return public_key_result(key_data)
      end
      public_key_result(content || "")
    end

    private def public_key_result(key_data : String) : PluginResult
      block, framing_error = first_pem_block(key_data)
      return load_failure("#{PEM_LOAD_HEADER} #{framing_error || "MalformedFraming"}") if block.nil?
      return load_failure(NO_PUBLIC_KEY_DELIMITERS) unless PUBLIC_KEY_TAGS.includes?(block.tag)

      key_file = File.tempname("pubkeyinfo")
      # Only the block cryptography reads: openssl over the whole file would
      # pick a later block it likes better.
      File.write(key_file, block.text)
      begin
        stdout_io = IO::Memory.new
        err = IO::Memory.new
        status = Process.run("openssl", ["pkey", "-pubin", "-in", key_file, "-noout"], output: stdout_io, error: err)
        unless status.success?
          return load_failure("#{COULD_NOT_DESERIALIZE}#{asn1_details(block.body)}")
        end

        text = openssl_out(["pkey", "-pubin", "-in", key_file, "-noout", "-text"])
        spki_der = openssl_der(["pkey", "-pubin", "-in", key_file, "-outform", "DER"])

        res = PluginResult.new(changed: false, failed: false, msg: "", key_order: SUCCESS_KEY_ORDER)
        # the Ansible module's result dict initializes these three BEFORE
        # get_info ever runs, so they appear (false/false/None) even on
        # SUCCESS - only a private key can ever be consistency-checked
        res.extra["can_load_key"] = JSON::Any.new(false)
        res.extra["can_parse_key"] = JSON::Any.new(false)
        res.extra["key_is_consistent"] = JSON::Any.new(nil)
        res.extra["fingerprints"] = X509CertInfo.fingerprints_any(spki_der) if spki_der

        key_type, key_public_data = classify_public_key(text || "")
        res.extra["type"] = JSON::Any.new(key_type)
        res.extra["public_data"] = JSON::Any.new(key_public_data.to_h { |k, v| {k, v} })
        res
      ensure
        File.delete(key_file) if File.exists?(key_file)
      end
    end

    # AnsibleModule validation order (ArgumentSpecValidator.validate):
    # required_one_of -> types -> choices -> mutually_exclusive ->
    # unsupported (deferred last). All types are str/path, nothing to
    # convert.
    private def validate_arguments : PluginResult?
      if @params["path"]?.nil? && @params["content"]?.nil?
        return failure("one of the following is required: path, content")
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
        return unsupported_params_error("community.crypto.openssl_publickey_info", unsupported, SPEC)
      end
      nil
    end

    private def failure(msg : String) : PluginResult
      res = PluginResult.new(changed: false, failed: true, msg: msg)
      res.extra["can_load_key"] = JSON::Any.new(false)
      res.extra["can_parse_key"] = JSON::Any.new(false)
      res.extra["key_is_consistent"] = JSON::Any.new(nil)
      res
    end

    private def load_failure(msg : String) : PluginResult
      failure("Error while deserializing key: #{msg}")
    end

    # The " Details: ASN.1 parsing error: ..." tail real appends when the DER
    # body does not deserialize. Only the outermost SEQUENCE frame is walked
    # (the same shapes x509_cert_info's certificate loader reproduces, in this
    # loader's Display wording); a body that frames correctly but fails the
    # SubjectPublicKeyInfo schema below it keeps the bare text.
    private def asn1_details(body : String) : String
      der = decode_pem_body(body)
      return "" unless der
      if error = asn1_outer_frame_error(der)
        " Details: ASN.1 parsing error: #{error}"
      else
        ""
      end
    end

    private def decode_pem_body(body : String) : Bytes?
      cleaned = body.gsub(/[ \t\r\n]/, "")
      return Bytes.empty if cleaned.empty?
      return nil if cleaned.size % 4 != 0
      return nil unless cleaned.matches?(/\A[A-Za-z0-9+\/]*={0,2}\z/)
      Base64.decode(cleaned)
    rescue
      nil
    end

    # The Rust asn1 crate's Display for the outer SEQUENCE: "short data
    # (needed at least N additional bytes)", "invalid length", "unexpected
    # tag (got Tag { ... })" or "extra data". nil when the frame is complete.
    private def asn1_outer_frame_error(bytes : Bytes) : String?
      return short_data(1) if bytes.empty?
      first = bytes[0]
      tag = asn1_tag(bytes)
      return short_data(1) unless tag
      tag_number, offset = tag
      return short_data(1) if offset >= bytes.size
      length, offset = asn1_length(bytes, offset)
      return "invalid length" unless length
      available = bytes.size - offset
      return short_data(length - available) if available < length
      return "extra data" if available > length
      return nil if first == 0x30_u8
      "unexpected tag (got Tag { value: #{tag_number}, constructed: #{(first & 0x20) != 0}, class: #{asn1_tag_class(first)} })"
    end

    private def short_data(needed : Int32) : String
      "short data (needed at least #{needed} additional bytes)"
    end

    # Tag number and the offset just past the tag, or nil when the
    # high-tag-number form runs out of bytes.
    private def asn1_tag(bytes : Bytes) : {Int64, Int32}?
      first = bytes[0]
      tag_number = (first & 0x1f).to_i64
      offset = 1
      return {tag_number, offset} unless tag_number == 0x1f_i64
      tag_number = 0_i64
      while offset < bytes.size
        byte = bytes[offset]
        offset += 1
        tag_number = (tag_number << 7) | (byte & 0x7f).to_i64
        return {tag_number, offset} if (byte & 0x80) == 0
      end
      nil
    end

    # Content length and the offset of the content; a nil length for a form
    # DER rejects (indefinite, longer than 4 bytes, or non-minimal).
    private def asn1_length(bytes : Bytes, offset : Int32) : {Int32?, Int32}
      byte = bytes[offset]
      offset += 1
      return {byte.to_i, offset} if byte < 0x80
      return {nil, offset} if byte == 0x80
      count = (byte & 0x7f).to_i
      return {nil, offset} if count > 4 || offset + count > bytes.size
      length = 0
      count.times { |i| length = (length << 8) | bytes[offset + i].to_i32 }
      return {nil, offset} if length < 0x80
      {length, offset + count}
    end

    private def asn1_tag_class(first : UInt8) : String
      case first >> 6
      when 0 then "Universal"
      when 1 then "Application"
      when 2 then "ContextSpecific"
      else        "Private"
      end
    end

    # Python's OSError str(): "[Errno 13] Permission denied: '/path'".
    private def os_error_text(path : String, ex : IO::Error) : String
      if errno = ex.os_error
        "[Errno #{errno.value}] #{errno.message}: '#{path}'"
      else
        "[Errno 0] #{ex.message}: '#{path}'"
      end
    end

    # One PEM section plus the exact bytes cryptography gets to decode.
    private record PemBlock, tag : String, body : String, text : String

    # The first PEM section, read the way cryptography's `pem::parse` reads
    # it: `-----BEGIN <tag>-----`, data, `-----END <tag>-----`. Returns the
    # block, or nil plus the PemError Debug repr when the framing itself is
    # broken (nil error = no block at all, which is MalformedFraming).
    private def first_pem_block(text : String) : {PemBlock?, String?}
      begin_at = text.byte_index("-----BEGIN ")
      return {nil, nil} unless begin_at
      tag_start = begin_at + "-----BEGIN ".bytesize
      tag_end = text.byte_index("-----", tag_start)
      return {nil, nil} unless tag_end
      tag = text.byte_slice(tag_start, tag_end - tag_start)
      end_marker = text.byte_index("-----END ", tag_end + "-----".bytesize)
      return {nil, nil} unless end_marker
      end_start = end_marker + "-----END ".bytesize
      end_tag_end = text.byte_index("-----", end_start)
      return {nil, nil} unless end_tag_end
      end_tag = text.byte_slice(end_start, end_tag_end - end_start)
      return {nil, "MissingBeginTag"} if tag.empty?
      return {nil, "MissingEndTag"} if end_tag.empty?
      return {nil, "MismatchedTags(#{tag.inspect}, #{end_tag.inspect})"} if tag != end_tag
      body = text.byte_slice(tag_end + "-----".bytesize, end_marker - (tag_end + "-----".bytesize))
      {PemBlock.new(tag, body, text.byte_slice(begin_at, end_tag_end + "-----".bytesize - begin_at)), nil}
    end

    # OpenSSL 3 dumps a DSA public key with no "DSA Public-Key" header for the
    # shared classifier to key on ("Public-Key: (N bit)" plus pub:/P:/Q:/G:
    # hex blocks), so DSA falls through there as "unknown". DSA is part of
    # this module's contract and the shared classifier deliberately skips it,
    # so the fields are filled here rather than in X509CertInfo - that keeps
    # x509_certificate_info's and openssl_csr_info's public_key_type /
    # public_key_data shapes exactly as they are verified today.
    private def classify_public_key(text : String) : Tuple(String, Hash(String, JSON::Any))
      key_type, data = X509CertInfo.classify_public_key(text)
      return {key_type, data} unless key_type == "unknown"
      dsa = dsa_public_data(text)
      dsa ? {"DSA", dsa} : {key_type, data}
    end

    # The module's dict order: size, p, q, g, y (the "pub:" block).
    private def dsa_public_data(text : String) : Hash(String, JSON::Any)?
      size = text.match(/(Public|Private)-Key:\s*\((\d+) bit/).try(&.[2].to_i) || return nil
      p = X509CertInfo.labeled_hex_value(text, "P:") || return nil
      q = X509CertInfo.labeled_hex_value(text, "Q:") || return nil
      g = X509CertInfo.labeled_hex_value(text, "G:") || return nil
      y = X509CertInfo.labeled_hex_value(text, "pub:") || return nil
      data = {} of String => JSON::Any
      data["size"] = JSON::Any.new(size)
      data["p"] = p
      data["q"] = q
      data["g"] = g
      data["y"] = y
      data
    end

    private def openssl_out(args : Array(String)) : String?
      stdout_io = IO::Memory.new
      err = IO::Memory.new
      status = Process.run("openssl", args, output: stdout_io, error: err)
      status.success? ? stdout_io.to_s : nil
    end

    private def openssl_der(args : Array(String)) : Bytes?
      stdout_io = IO::Memory.new
      err = IO::Memory.new
      status = Process.run("openssl", args, output: stdout_io, error: err)
      status.success? ? stdout_io.to_slice : nil
    end
  end
end

# Plugin entry point
input = STDIN.gets_to_end
config = JSON.parse(input)
plugin = Krikri::OpensslPublickeyInfoPlugin.new(config)
plugin.run
