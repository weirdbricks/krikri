require "json"
require "openssl/digest"
require "../param_sentinels"
require "../py_set"
require "base64"

module Krikri
  # Shared X.509 certificate parsing for the community.crypto info
  # modules (`x509_certificate_info`, `get_certificate`). Both plugins
  # need the same field set - subject/issuer dicts, validity, extensions,
  # fingerprints, public key data - so it lives here once, driven by the
  # `openssl` CLI (the same backend choice every other crypto plugin in
  # this tree makes; there is no Python cryptography library to lean on
  # on the target host).
  #
  # Field vocabularies were matched against the Ansible module
  # (community.crypto 3.1.1, ansible-core 2.19.4), whose own output comes
  # from Python's `cryptography` library mapped through OpenSSL's
  # objects.txt long names - which is exactly the vocabulary `openssl
  # x509 -text` itself prints, so most fields read straight off that
  # output. The module sorts every list-valued extension it returns
  # (key usage, extended key usage, basic constraints), which openssl
  # does not do, so parsed entries are sorted here.
  #
  # `extensions_by_oid` (the DER-encoded value of every extension) comes
  # from the same asn1parse walk for certificates and CSRs - see
  # parse_extensions_by_oid.
  #
  # Integers wider than Int64 (RSA moduli, EC coordinates, most serial
  # numbers) go out as JSON numbers too - see json_int.
  module X509CertInfo
    # hashlib.algorithms_guaranteed - ALL of it, including the two SHAKE
    # XOFs: the Ansible module emits them too (its bare hexdigest() call
    # raises TypeError on the XOFs and falls back to hexdigest(32), i.e.
    # 32 BYTES for both shake_128 and shake_256). Crystal's
    # OpenSSL::Digest cannot finalize an XOF (EVP_DigestFinal_ex has no
    # XOF length knob - live-verified: it errors on both), so the SHAKE
    # pair goes through the `openssl dgst -shakeN -xoflen 32` CLI
    # instead (OpenSSL 3.0+, jammy's 3.0.2 included). On an older
    # openssl the CLI call fails and the two entries are omitted - the
    # same graceful degradation the hash loop's rescue already applies.
    # Everything else is emitted under the Ansible module's Python
    # algorithm names.
    FINGERPRINT_ALGORITHMS = {
      "md5"      => "md5",
      "sha1"     => "sha1",
      "sha224"   => "sha224",
      "sha256"   => "sha256",
      "sha384"   => "sha384",
      "sha512"   => "sha512",
      "sha3_224" => "sha3-224",
      "sha3_256" => "sha3-256",
      "sha3_384" => "sha3-384",
      "sha3_512" => "sha3-512",
      "blake2b"  => "blake2b512",
      "blake2s"  => "blake2s256",
    }

    # The two SHAKE XOFs under their real-module (hashlib) names. The
    # digest length is fixed at 32 bytes - the Ansible module's
    # `hexdigest(32)` fallback, not the XOF's nominal block size.
    SHAKE_ALGORITHMS = {
      "shake_128" => "shake128",
      "shake_256" => "shake256",
    }

    # A value that fits Int64 stays a JSON number (matching the real
    # module's Python ints); anything wider - RSA moduli, ECC
    # coordinates, big serial numbers - goes out as the
    # BIGINT_SENTINEL_PREFIX-marked decimal string, because this engine's
    # result world is JSON::Any (Int64 at widest) and truncating digits
    # would be worse than a string. BasePlugin#run_and_capture rewrites
    # the marked string to its bare digits on the JSON wire, and the
    # controller's bigint-aware parse (Krikri::BigJson) turns those bytes
    # back into the marked string - so every renderer downstream prints
    # the value exactly like Ansible's Python int.
    def self.json_int(decimal : String) : JSON::Any
      JSON::Any.new(decimal.to_i64? || Krikri.bigint_sentinel(decimal))
    rescue
      JSON::Any.new(decimal)
    end

    # Hex string -> decimal string, for values far wider than Int64 (an
    # RSA modulus is 2048+ bits). Base-10 school multiplication over the
    # hex nibbles - no BigInt shard in this tree.
    def self.big_hex_to_decimal(hex : String) : String
      # A leading 0x00 (or zero nibble) is openssl's sign byte, not part
      # of the magnitude.
      hex = hex.lstrip('0')
      return "0" if hex.empty?
      digits = [] of UInt8
      hex.each_char do |char|
        nibble = char.to_i?(16)
        return hex unless nibble
        carry = nibble
        i = digits.size
        while i > 0
          i -= 1
          value = digits[i].to_i32 * 16 + carry
          digits[i] = (value % 10).to_u8
          carry = value // 10
        end
        while carry > 0
          digits.unshift((carry % 10).to_u8)
          carry //= 10
        end
      end
      digits.empty? ? "0" : digits.join
    end

    # `hashlib.__always_supported`'s own order: the tuple CPython turns into
    # the `algorithms_guaranteed` set. The set's table layout - and so the
    # order the module's fingerprint dicts come back in - depends on the
    # insertion order, which is why this cannot be this tree's table order
    # (blake2b/blake2s sit before the sha3 family in Python, after it here).
    FINGERPRINT_SET_INSERTION_ORDER = %w[
      md5 sha1 sha224 sha256 sha384 sha512 blake2b blake2s
      sha3_224 sha3_256 sha3_384 sha3_512 shake_128 shake_256
    ]

    def self.fingerprints(data : Bytes) : Hash(String, JSON::Any)
      computed = {} of String => JSON::Any
      FINGERPRINT_ALGORITHMS.each do |py_name, ossl_name|
        hex = OpenSSL::Digest.new(ossl_name).update(data).final.hexstring
        computed[py_name] = JSON::Any.new(hex.chars.each_slice(2).map(&.join).join(":"))
      end
      SHAKE_ALGORITHMS.each do |py_name, ossl_name|
        hex = shake_hexstring(ossl_name, data)
        computed[py_name] = JSON::Any.new(hex.chars.each_slice(2).map(&.join).join(":")) if hex
      end
      # The module iterates a Python set, so its dict order is that set's
      # hash-table order. It is only reproducible under PYTHONHASHSEED=0 (the
      # seed krikri-role-tester and the divergence corpus pin - see PyHash);
      # under any other seed two real runs disagree with each other, so the
      # table order above is the best available there.
      order = PyHash.fixed_seed? ? PySet(String).from(FINGERPRINT_SET_INSERTION_ORDER).to_a : FINGERPRINT_SET_INSERTION_ORDER
      result = {} of String => JSON::Any
      order.each do |py_name|
        result[py_name] = computed[py_name] if computed.has_key?(py_name)
      end
      result
    rescue
      {} of String => JSON::Any
    end

    # `openssl dgst -shakeN -xoflen 32 -hex` over the raw bytes: the
    # output line's last "="-separated field is the hex digest. nil when
    # the local openssl predates the XOF flags (pre-3.0).
    private def self.shake_hexstring(ossl_name : String, data : Bytes) : String?
      stdout_io = IO::Memory.new
      status = Process.run("openssl", ["dgst", "-#{ossl_name}", "-xoflen", "32", "-hex"],
        input: IO::Memory.new(data), output: stdout_io, error: IO::Memory.new)
      return nil unless status.success?
      hex = stdout_io.to_s.split("=").last?.to_s.strip
      hex.empty? ? nil : hex
    rescue
      # No openssl CLI on the target: omit the two XOF fingers as
      # documented rather than dropping every fingerprint.
      nil
    end

    def self.fingerprints_any(data : Bytes) : JSON::Any
      JSON::Any.new(fingerprints(data).to_h { |k, v| {k, v} })
    end

    # The main entry point: *cert_pem* is the PEM text of one
    # certificate. Returns the module's result fields as a hash, or nil
    # if openssl cannot parse it at all.
    def self.parse(cert_pem : String, now : Time = Time.utc) : Hash(String, JSON::Any)?
      pem_file = File.tempname("x509info")
      File.write(pem_file, cert_pem)
      begin
        text = run_openssl(["x509", "-in", pem_file, "-noout", "-text"])
        return nil unless text

        names = run_openssl(["x509", "-in", pem_file, "-noout", "-subject", "-issuer", "-nameopt", "lname,utf8"])
        dates = run_openssl(["x509", "-in", pem_file, "-noout", "-startdate", "-enddate"])
        serial = run_openssl(["x509", "-in", pem_file, "-noout", "-serial"])
        pubkey_pem = run_openssl(["x509", "-in", pem_file, "-noout", "-pubkey"])
        der = der_bytes(["x509", "-in", pem_file, "-outform", "DER"])
        spki_der = nil
        if pubkey_pem
          pubkey_file = File.tempname("x509pub")
          File.write(pubkey_file, pubkey_pem)
          begin
            spki_der = der_bytes(["pkey", "-pubin", "-in", pubkey_file, "-outform", "DER"])
          ensure
            File.delete(pubkey_file) if File.exists?(pubkey_file)
          end
        end

        result = {} of String => JSON::Any
        parse_version_and_signature(text, result)
        parse_names(names, result)
        parse_validity(dates, now, result)
        parse_serial(serial, result)
        parse_extensions(text, result, other_name_san_entries(cert_pem))
        parse_public_key(pubkey_pem, spki_der, result)

        # The cert get_info has no name-constraints getter (only csr_info's
        # does), so a certificate carrying that extension must not grow the
        # shared parse's name_constraints_* keys.
        {"name_constraints_permitted", "name_constraints_excluded",
         "name_constraints_critical"}.each { |key| result.delete(key) }

        # The real module's extension getters return (None, False) for
        # every extension the certificate does not carry - the keys are
        # ALWAYS present, the values None (observed against
        # community.crypto 3.1.1; the CSR half applies the same rule).
        {"basic_constraints", "key_usage", "extended_key_usage",
         "ocsp_must_staple", "subject_alt_name"}.each do |key|
          result[key] = JSON::Any.new(nil) unless result.has_key?(key)
          result["#{key}_critical"] = JSON::Any.new(false) unless result.has_key?("#{key}_critical")
        end
        {"subject_key_identifier", "authority_key_identifier", "authority_cert_issuer",
         "authority_cert_serial_number", "ocsp_uri", "issuer_uri"}.each do |key|
          result[key] = JSON::Any.new(nil) unless result.has_key?(key)
        end
        # The same asn1parse walk as the CSR half: in a certificate an OBJECT followed by a
        # sibling OCTET STRING only occurs inside the extensions SEQUENCE.
        result["extensions_by_oid"] = JSON::Any.new(parse_extensions_by_oid(cert_pem))

        result["fingerprints"] = fingerprints_any(der) if der
        result["public_key_fingerprints"] = fingerprints_any(spki_der) if spki_der
        result
      ensure
        File.delete(pem_file) if File.exists?(pem_file)
      end
    end

    # cryptography's fixed prefix for every PEM-loading failure, followed by
    # the Rust `pem`/`asn1` crate's error Debug repr.
    PEM_LOAD_HEADER = "Unable to load PEM file. See https://cryptography.io/en/latest/faq/#why-can-t-i-import-my-pem-file for more details."

    # x509::find_in_pem's no-match message: the PEM parses, but holds no
    # block with the certificate tag.
    NO_CERTIFICATE_DELIMITERS = "Valid PEM but no BEGIN CERTIFICATE/END CERTIFICATE delimiters. Are you sure this is a certificate?"

    # What this backend can say when it could not parse the input but the
    # failure is beyond what it reproduces (see certificate_load_error).
    UNPARSABLE_CERTIFICATE = "Unable to parse the certificate"

    # The msg the Ansible module's fail_json carries for input openssl could
    # not parse. The module does not use an openssl-style message: it hands
    # the bytes to cryptography's `load_pem_x509_certificate` (always, for
    # `content:`) or, for `path:`, to `load_der_x509_certificate` unless
    # community.crypto's identify_pem_format sees a PEM block, and reports
    # str(ValueError). The PEM-level shapes and the outermost ASN.1 frame
    # (the failures a wrong file actually hits) are reproduced byte for
    # byte; anything deeper - a well-framed but structurally invalid
    # certificate, or a base64 body error - keeps the generic text, because
    # the Rust asn1 crate's schema-level errors would need the whole
    # Certificate/TbsCertificate walk to be replayed.
    def self.certificate_load_error(raw : String, path_mode : Bool) : String
      blocks = pem_blocks(raw)
      if path_mode && blocks.empty?
        if framing = asn1_outer_framing_error(raw.to_slice)
          return "Cannot parse DER certificate: #{framing}"
        end
      else
        return "#{PEM_LOAD_HEADER} MalformedFraming" if blocks.empty?
        certificate = blocks.find { |block| block[0] == "CERTIFICATE" }
        return NO_CERTIFICATE_DELIMITERS unless certificate
        if der = decode_pem_body(certificate[1])
          return framing if (framing = asn1_outer_framing_error(der))
        end
      end
      UNPARSABLE_CERTIFICATE
    end

    # A PEM section as {tag, base64 body}. The Rust `pem` crate the collection
    # uses only pairs a BEGIN with an END carrying the same tag; a truncated
    # or mismatched section is no section at all to it.
    private def self.pem_blocks(raw : String) : Array({String, String})
      blocks = [] of {String, String}
      offset = 0
      while begin_at = raw.byte_index("-----BEGIN ", offset)
        tag_start = begin_at + "-----BEGIN ".bytesize
        tag_end = raw.byte_index("-----", tag_start)
        break unless tag_end
        tag = raw.byte_slice(tag_start, tag_end - tag_start)
        body_start = tag_end + "-----".bytesize
        end_at = raw.byte_index("-----END ", body_start)
        break unless end_at
        end_tag_start = end_at + "-----END ".bytesize
        end_tag_end = raw.byte_index("-----", end_tag_start)
        break unless end_tag_end
        end_tag = raw.byte_slice(end_tag_start, end_tag_end - end_tag_start)
        blocks << {tag, raw.byte_slice(body_start, end_at - body_start)} if tag == end_tag
        offset = end_tag_end + "-----".bytesize
      end
      blocks
    end

    # nil for anything the Rust base64 engine would reject; the caller keeps
    # the generic text then, rather than guessing InvalidPadding/InvalidByte
    # positions.
    private def self.pem_header_block(payload : String) : String
      if index = payload.byte_index("\n\n")
        payload.byte_slice(0, index)
      elsif index = payload.byte_index("\r\n\r\n")
        payload.byte_slice(0, index)
      else
        ""
      end
    end

    private def self.decode_pem_body(body : String) : Bytes?
      # Byte-oriented: a file the user pointed at may not be UTF-8 at all,
      # and String#each_char would raise on it before any check runs.
      cleaned = Bytes.new(body.bytesize)
      size = 0
      body.each_byte do |byte|
        next if byte == 0x20 || byte == 0x09 || byte == 0x0a || byte == 0x0d
        cleaned[size] = byte
        size += 1
      end
      return nil if size == 0 || size % 4 != 0
      base64 = String.new(cleaned[0, size])
      return nil unless base64.matches?(/\A[A-Za-z0-9+\/]*={0,2}\z/)
      Base64.decode(base64)
    rescue
      nil
    end

    # The Rust asn1 crate's outer-frame failure for a certificate DER, in the
    # "error parsing asn1 value: ParseError { ... }" form. nil when the outer
    # SEQUENCE is complete: whatever failed after that is a schema-level
    # error this backend does not reproduce.
    private def self.asn1_outer_framing_error(bytes : Bytes) : String?
      return short_data(1) if bytes.empty?
      first = bytes[0]
      offset = 1
      tag_number = (first & 0x1f).to_i64
      if tag_number == 0x1f
        # high-tag-number form; a number below 31 is a non-minimal encoding
        tag_number = 0
        loop do
          return short_data(1) if offset >= bytes.size
          byte = bytes[offset]
          offset += 1
          tag_number = (tag_number << 7) | (byte & 0x7f).to_i64
          break if (byte & 0x80) == 0
        end
        return "error parsing asn1 value: ParseError { kind: InvalidTag }" if tag_number < 0x1f
      end

      return short_data(1) if offset >= bytes.size
      length_byte = bytes[offset]
      offset += 1
      length = 0
      if length_byte == 0x80
        return "error parsing asn1 value: ParseError { kind: InvalidLength }"
      elsif length_byte < 0x80
        length = length_byte.to_i
      else
        count = (length_byte & 0x7f).to_i
        return "error parsing asn1 value: ParseError { kind: InvalidLength }" if count > 4
        return short_data(offset + count - bytes.size) if offset + count > bytes.size
        count.times { |i| length = (length << 8) | bytes[offset + i].to_i32 }
        # DER requires the shortest form, and the crate rejects a long form
        # that could have been a single byte.
        return "error parsing asn1 value: ParseError { kind: InvalidLength }" if length < 0x80
        offset += count
      end

      available = bytes.size - offset
      return short_data(length - available) if available < length
      return nil if first == 0x30_u8
      tag_class = case first >> 6
                  when 0 then "Universal"
                  when 1 then "Application"
                  when 2 then "ContextSpecific"
                  else        "Private"
                  end
      "error parsing asn1 value: ParseError { kind: UnexpectedTag { actual: Tag { value: #{tag_number}, constructed: #{(first & 0x20) != 0}, class: #{tag_class} } } }"
    end

    private def self.short_data(needed : Int32) : String
      "error parsing asn1 value: ParseError { kind: ShortData { needed: #{needed} } }"
    end

    # The openssl_csr_info half of the family: parses a PKCS#10
    # certificate request and returns the fields the Ansible module
    # (community.crypto 3.1.1, csr_info.py's get_info) returns that this
    # openssl-CLI backend can produce: subject, subject_ordered,
    # key_usage/extended_key_usage/basic_constraints/ocsp_must_staple/
    # subject_alt_name (each with its _critical flag, absent exactly
    # when the extension is absent - matching the real backend's None),
    # public_key, public_key_type, public_key_data,
    # public_key_fingerprints, and signature_valid (openssl's own
    # `req -verify` - the Ansible module asks cryptography's
    # is_signature_valid).
    #
    # Same deliberate divergence as the certificate half above:
    # extensions_by_oid, subject_key_identifier, authority_key_identifier
    # and the name_constraints_* fields are not returned (they need an
    # ASN.1 decoder this tree does not carry).
    # cryptography's message for a PEM holding no CSR block (the Rust
    # x509 loader's find_in_pem wording).
    NO_CSR_DELIMITERS = "Valid PEM but no BEGIN CERTIFICATE REQUEST/END CERTIFICATE REQUEST delimiters. Are you sure this is a CSR?"

    # The ValueError text community.crypto's csr_info reports when
    # cryptography cannot load the input. load_pem_x509_csr only ever takes
    # PEM, so a DER file is MalformedFraming; the PEM scan mirrors the Rust
    # pem crate's framing errors and base64 validation, and a well-framed
    # body is checked down to the outermost ASN.1 SEQUENCE frame.
    def self.csr_load_error(raw : String) : String
      sections, scan_error = csr_pem_sections(raw)
      return "#{PEM_LOAD_HEADER} #{scan_error}" if scan_error
      return "#{PEM_LOAD_HEADER} MalformedFraming" if sections.empty?
      section = sections.find { |candidate| candidate[0] == "CERTIFICATE REQUEST" }
      return NO_CSR_DELIMITERS unless section
      body = section[1]
      if base64_error = pem_base64_error(body)
        return "#{PEM_LOAD_HEADER} #{base64_error}"
      end
      der = decode_pem_body(body)
      return UNPARSABLE_CERTIFICATE if der.nil?
      if framing = asn1_outer_framing_error(der)
        return framing
      end
      if schema = csr_schema_error(der)
        return schema
      end
      UNPARSABLE_CERTIFICATE
    rescue
      UNPARSABLE_CERTIFICATE
    end

    # The PKCS#10 schema walk the Rust asn1 crate performs after the outer
    # SEQUENCE frame: enough of CertificationRequest's field layout to name
    # the same field locations the module's ValueError reports for an empty
    # or mistagged field. nil when the frame agrees with the schema.
    private def self.csr_schema_error(der : Bytes) : String?
      header = asn1_tlv_span(der, 0)
      return nil unless header && header[0] == 0x30_u8
      content_start = header[1]
      content_end = header[2]
      cursor = content_start
      outer_loc = ["Csr::csr_info"]

      first = csr_expect_tlv(der, cursor, content_end, 0x30_u8, outer_loc)
      return first.as(String) if first.is_a?(String)
      inner = first.as({UInt8, Int32, Int32, Int32})
      inner_next = inner[3]
      cursor = inner[1]

      version_loc = ["Csr::csr_info", "CertificationRequestInfo::version"]
      r = csr_expect_tlv(der, cursor, inner[2], 0x02_u8, version_loc)
      return r.as(String) if r.is_a?(String)
      cursor = r.as({UInt8, Int32, Int32, Int32})[3]

      subject_loc = ["Csr::csr_info", "CertificationRequestInfo::subject"]
      r = csr_expect_tlv(der, cursor, inner[2], 0x30_u8, subject_loc)
      return r.as(String) if r.is_a?(String)
      cursor = r.as({UInt8, Int32, Int32, Int32})[3]

      spki_loc = ["Csr::csr_info", "CertificationRequestInfo::spki"]
      r = csr_expect_tlv(der, cursor, inner[2], 0x30_u8, spki_loc)
      return r.as(String) if r.is_a?(String)
      cursor = r.as({UInt8, Int32, Int32, Int32})[3]

      if cursor < inner[2]
        attr_loc = ["Csr::csr_info", "CertificationRequestInfo::attributes"]
        r = csr_expect_tlv(der, cursor, inner[2], 0xa0_u8, attr_loc)
        return r.as(String) if r.is_a?(String)
      end

      cursor = inner_next
      r = csr_expect_tlv(der, cursor, content_end, 0x30_u8, outer_loc)
      return r.as(String) if r.is_a?(String)
      cursor = r.as({UInt8, Int32, Int32, Int32})[3]
      r = csr_expect_tlv(der, cursor, content_end, 0x03_u8, outer_loc)
      return r.as(String) if r.is_a?(String)
      nil
    rescue
      nil
    end

    private def self.asn1_tlv_span(bytes : Bytes, offset : Int32) : {UInt8, Int32, Int32, Int32}?
      entry = read_der(bytes, offset)
      return nil unless entry
      tag, content, next_offset = entry
      {tag, next_offset - content.size, next_offset, next_offset}
    end

    private def self.csr_expect_tlv(bytes : Bytes, offset : Int32, limit : Int32,
                                    expected : UInt8, location : Array(String)) : String | {UInt8, Int32, Int32, Int32}
      return asn1_parse_error("ShortData { needed: 1 }", location) if offset >= limit
      header = asn1_tlv_span(bytes, offset)
      return asn1_parse_error("ShortData { needed: 1 }", location) unless header
      tag, content_start, content_end, next_offset = header
      return asn1_parse_error("ShortData { needed: 1 }", location) if content_end > limit
      if tag != expected
        class_name = case tag >> 6
                     when 0 then "Universal"
                     when 1 then "Application"
                     when 2 then "ContextSpecific"
                     else        "Private"
                     end
        return asn1_parse_error(
          "UnexpectedTag { actual: Tag { value: #{(tag & 0x1f).to_i32}, constructed: #{(tag & 0x20) != 0}, class: #{class_name} } }",
          location)
      end
      {tag, content_start, content_end, next_offset}
    end

    private def self.asn1_parse_error(kind : String, location : Array(String)? = nil) : String
      loc = location ? ", location: [#{location.map(&.inspect).join(", ")}]" : ""
      "error parsing asn1 value: ParseError { kind: #{kind}#{loc} }"
    end

    # {tag, body} sections with the first Rust pem-crate error, if any.
    private def self.csr_pem_sections(text : String) : {Array({String, String}), String?}
      sections = [] of {String, String}
      offset = 0
      loop do
        begin_at = text.byte_index("-----BEGIN ", offset)
        break unless begin_at
        tag_start = begin_at + "-----BEGIN ".bytesize
        tag_end = text.byte_index("-----", tag_start)
        break unless tag_end
        tag = text.byte_slice(tag_start, tag_end - tag_start)
        payload_start = tag_end + "-----".bytesize
        while payload_start < text.bytesize
          byte = text.byte_at(payload_start)
          if byte == 0x20 || byte == 0x09 || byte == 0x0a || byte == 0x0d
            payload_start += 1
          else
            break
          end
        end
        end_marker = text.byte_index("-----END ", payload_start)
        break unless end_marker
        end_start = end_marker + "-----END ".bytesize
        end_tag_end = text.byte_index("-----", end_start)
        break unless end_tag_end
        end_tag = text.byte_slice(end_start, end_tag_end - end_start)
        return {sections, "MissingBeginTag"} if tag.empty?
        return {sections, "MissingEndTag"} if end_tag.empty?
        return {sections, "MismatchedTags(#{tag.inspect}, #{end_tag.inspect})"} if tag != end_tag
        body = text.byte_slice(payload_start, end_marker - payload_start)
        headers = pem_header_block(body)
        body = body[(headers.bytesize + (headers.empty? ? 0 : 2))..] unless headers.empty?
        if error = pem_base64_error(body)
          return {sections, error}
        end
        sections << {tag, body}
        offset = end_tag_end + "-----".bytesize
      end
      {sections, nil}
    end

    # Rust pem crate errors for a section body: InvalidData(InvalidByte(pos,
    # byte)) for a character outside the base64 alphabet and
    # InvalidData(InvalidLength(n)) for a length not a multiple of 4 after
    # stripping whitespace.
    private def self.pem_base64_error(body : String) : String?
      cleaned = [] of {UInt8, Int32}
      index = 0
      while index < body.bytesize
        byte = body.byte_at(index)
        unless byte == 0x20 || byte == 0x09 || byte == 0x0a || byte == 0x0d
          cleaned << {byte, index}
        end
        index += 1
      end
      pos = 0
      cleaned.each do |body_byte, _index|
        valid = (body_byte >= 'A'.ord && body_byte <= 'Z'.ord) ||
                (body_byte >= 'a'.ord && body_byte <= 'z'.ord) ||
                (body_byte >= '0'.ord && body_byte <= '9'.ord) ||
                body_byte == '+'.ord || body_byte == '/'.ord || body_byte == '='.ord
        return "InvalidData(InvalidByte(#{pos}, #{body_byte.to_i32}))" unless valid
        pos += 1
      end
      # A padding '=' may only appear in the final two positions and the
      # total data length must be a multiple of 4.
      return "InvalidData(InvalidLength(#{cleaned.size}))" if cleaned.size % 4 != 0
      nil
    end

    def self.parse_csr(csr_pem : String, name_encoding : String = "ignore") : Hash(String, JSON::Any)?
      pem_file = File.tempname("csrinfo")
      File.write(pem_file, csr_pem)
      begin
        text = run_openssl(["req", "-in", pem_file, "-noout", "-text"])
        return nil unless text

        names = run_openssl(["req", "-in", pem_file, "-noout", "-subject", "-nameopt", "lname,utf8"])
        pubkey_pem = run_openssl(["req", "-in", pem_file, "-noout", "-pubkey"])

        spki_der = nil
        if pubkey_pem
          pubkey_file = File.tempname("csrpub")
          File.write(pubkey_file, pubkey_pem)
          begin
            spki_der = der_bytes(["pkey", "-pubin", "-in", pubkey_file, "-outform", "DER"])
          ensure
            File.delete(pubkey_file) if File.exists?(pubkey_file)
          end
        end

        result = {} of String => JSON::Any
        parse_names(names, result)
        # the real csr_info has no issuer fields (a CSR carries none)
        result.delete("issuer")
        result.delete("issuer_ordered")
        parse_extensions(text, result, other_name_san_entries(csr_pem), name_encoding)
        # csr_info's backend has no OCSP/issuer URI getters (only
        # x509_certificate_info does); the shared AIA parser must not leak
        # those keys into a CSR result.
        result.delete("ocsp_uri")
        result.delete("issuer_uri")
        parse_public_key(pubkey_pem, spki_der, result)
        result["public_key_fingerprints"] = fingerprints_any(spki_der) if spki_der
        result["signature_valid"] = JSON::Any.new(signature_valid?(pem_file))

        # the real backend's extension getters return (None, False) for
        # every extension the request does not carry - the keys are
        # ALWAYS present, the values None
        {"basic_constraints", "key_usage", "extended_key_usage",
         "ocsp_must_staple", "subject_alt_name"}.each do |key|
          result[key] = JSON::Any.new(nil) unless result.has_key?(key)
          result["#{key}_critical"] = JSON::Any.new(false) unless result.has_key?("#{key}_critical")
        end
        result["name_constraints_permitted"] = JSON::Any.new(nil) unless result.has_key?("name_constraints_permitted")
        result["name_constraints_excluded"] = JSON::Any.new(nil) unless result.has_key?("name_constraints_excluded")
        result["name_constraints_critical"] = JSON::Any.new(false) unless result.has_key?("name_constraints_critical")
        result["subject_key_identifier"] = JSON::Any.new(nil) unless result.has_key?("subject_key_identifier")
        result["authority_key_identifier"] = JSON::Any.new(nil) unless result.has_key?("authority_key_identifier")
        result["authority_cert_issuer"] = JSON::Any.new(nil) unless result.has_key?("authority_cert_issuer")
        result["authority_cert_serial_number"] = JSON::Any.new(nil) unless result.has_key?("authority_cert_serial_number")

        result
      ensure
        File.delete(pem_file) if File.exists?(pem_file)
      end
    end

    # The real csr_info get_info()'s own key order (community.crypto's
    # module_backends/csr_info.py CSRInfoRetrieval.get_info) - the
    # controller backfills failed/changed after these.
    CSR_INFO_KEY_ORDER = %w[
      subject subject_ordered key_usage key_usage_critical
      extended_key_usage extended_key_usage_critical basic_constraints
      basic_constraints_critical ocsp_must_staple ocsp_must_staple_critical
      subject_alt_name subject_alt_name_critical name_constraints_permitted
      name_constraints_excluded name_constraints_critical public_key
      public_key_type public_key_data public_key_fingerprints
      subject_key_identifier authority_key_identifier authority_cert_issuer
      authority_cert_serial_number extensions_by_oid signature_valid
    ]

    # parse_csr's output reordered into the real get_info() order, with
    # extensions_by_oid added - the shape both openssl_csr_info (as the
    # task result) and openssl_csr (as its diff's before/after payload)
    # must reproduce.
    def self.csr_info_ordered(csr_pem : String, name_encoding : String = "ignore") : Hash(String, JSON::Any)?
      info = parse_csr(csr_pem, name_encoding)
      return nil unless info
      info["extensions_by_oid"] = JSON::Any.new(parse_extensions_by_oid(csr_pem))
      ordered = {} of String => JSON::Any
      CSR_INFO_KEY_ORDER.each do |key|
        ordered[key] = info[key] if info.has_key?(key)
      end
      info.each { |k, v| ordered[k] = v unless ordered.has_key?(k) }
      ordered
    end

    # The Ansible module's extensions_by_oid:
    # cryptography_get_extensions_from_csr - {dotted_oid: {"critical":
    # bool, "value": base64(DER of the extension value)}}. The extension
    # value DER is exactly the content of each extension entry's
    # extnValue OCTET STRING, which `openssl asn1parse` prints verbatim
    # as a [HEX DUMP]. asn1parse only names known OIDs symbolically, so a
    # name table covers the standard X509v3 extensions and an already
    # dotted OBJECT passes through; names outside the table are skipped
    # (an unknown key would be wrong, a missing one merely incomplete).
    # Non-extension PKCS#9 request attributes (challengePassword etc.)
    # have the same SEQUENCE{OBJECT,OCTET STRING} shape - their OIDs are
    # excluded explicitly.
    EXTENSION_OID_NAMES = {
      "X509v3 Subject Alternative Name"     => "2.5.29.17",
      "X509v3 Issuer Alternative Name"      => "2.5.29.18",
      "X509v3 Basic Constraints"            => "2.5.29.19",
      "X509v3 Key Usage"                    => "2.5.29.15",
      "X509v3 Extended Key Usage"           => "2.5.29.37",
      "X509v3 Subject Key Identifier"       => "2.5.29.14",
      "X509v3 Authority Key Identifier"     => "2.5.29.35",
      "X509v3 CRL Distribution Points"      => "2.5.29.31",
      "X509v3 Freshest CRL"                 => "2.5.29.46",
      "X509v3 Authority Information Access" => "1.3.6.1.5.5.7.1.1",
      "Authority Information Access"        => "1.3.6.1.5.5.7.1.1",
      "Subject Information Access"          => "1.3.6.1.5.5.7.1.11",
      "CT Precertificate SCTs"              => "1.3.6.1.4.1.11129.2.4.2",
      "CT Precertificate Poison"            => "1.3.6.1.4.1.11129.2.4.3",
      "X509v3 Subject Information Access"   => "1.3.6.1.5.5.7.1.11",
      "X509v3 Name Constraints"             => "2.5.29.30",
      "X509v3 Policy Constraints"           => "2.5.29.36",
      "X509v3 Certificate Policies"         => "2.5.29.32",
      "X509v3 Policy Mappings"              => "2.5.29.33",
      "X509v3 Inhibit Any-Policy"           => "2.5.29.54",
      "X509v3 CRL Number"                   => "2.5.29.20",
      "X509v3 Reason Code"                  => "2.5.29.21",
      "X509v3 Invalidity Date"              => "2.5.29.24",
      "OCSP No Check"                       => "1.3.6.1.5.5.7.48.1.5",
      "TLS Feature"                         => "1.3.6.1.5.5.7.1.24",
      "X509v3 Signed Certificate Timestamp" => "1.3.6.1.4.1.11129.2.4.2",
      "X509v3 Certificate Type"             => "2.16.840.1.113730.1.1",
      "X509v3 Netscape Cert Type"           => "2.16.840.1.113730.1.1",
      "X509v3 S/MIME Capabilities"          => "1.2.840.113549.1.9.15",
    }

    # Request attributes that share the extension shape but are not
    # X.509 extensions.
    NON_EXTENSION_OIDS = [
      "1.2.840.113549.1.9.7",  # challengePassword
      "1.2.840.113549.1.9.9",  # extensionRequest
      "1.2.840.113549.1.9.14", # extensionRequest (older spelling)
      "1.2.840.113549.1.9.3",  # contentType
      "1.2.840.113549.1.9.4",  # messageDigest
      "1.2.840.113549.1.9.26", # unstructuredName (pkcs9)
    ]

    def self.parse_extensions_by_oid(csr_pem : String) : Hash(String, JSON::Any)
      pem_file = File.tempname("csrext")
      File.write(pem_file, csr_pem)
      begin
        text = run_openssl(["asn1parse", "-in", pem_file]) || ""
      ensure
        File.delete(pem_file) if File.exists?(pem_file)
      end

      result = {} of String => JSON::Any
      last_oid : String? = nil
      last_oid_depth = -1
      critical = false
      text.each_line do |line|
        # "  348:d=7  hl=2 l=  24 prim: OCTET STRING      [HEX DUMP]:30..."
        # The value follows the type as ":<text>", except an OCTET STRING's, which openssl
        # prints as "[HEX DUMP]:<hex>" with no leading colon (missing that alternative left
        # every extensions_by_oid empty).
        md = line.match(/\A\s*(\d+):d=(\d+)\s+hl=\d+\s+l=\s*(\d+)\s+(prim|cons):\s*([A-Z0-9 ]+?)\s*(:.*|\[HEX DUMP\]:.*)?\s*\z/)
        next unless md
        depth = md[2].to_i
        kind = md[4]
        type = md[5].strip
        value = md[6]?.try { |raw| raw.starts_with?(':') ? raw[1..] : raw }
        if kind == "prim" && type == "OBJECT"
          last_oid = value.try(&.strip)
          last_oid_depth = depth
          critical = false
          # extnID, critical and extnValue are siblings in the Extension SEQUENCE, so asn1parse
          # prints them at the SAME depth (the old "+ 1" never matched: every certificate and
          # CSR came back with an empty extensions_by_oid).
        elsif kind == "prim" && type == "BOOLEAN" && depth == last_oid_depth
          # a non-DEFAULT TRUE boolean prints ":255"
          critical = value.try(&.strip) == "255"
        elsif kind == "prim" && type == "OCTET STRING" && depth == last_oid_depth &&
              (hex = value.try { |v| v.starts_with?("[HEX DUMP]:") ? v["[HEX DUMP]:".size..] : nil })
          if oid = resolve_extension_oid(last_oid)
            der = slice_from_hex(hex)
            result[oid] = JSON::Any.new({
              "critical" => JSON::Any.new(critical),
              "value"    => JSON::Any.new(Base64.strict_encode(der)),
            }.to_h { |k, v| {k, v} })
          end
          last_oid = nil
          critical = false
        elsif kind == "cons"
          # an extension's three fields are all primitive: any structure between an OBJECT
          # and an OCTET STRING means the OBJECT was not an extnID
          last_oid = nil
        end
      end
      result
    rescue
      {} of String => JSON::Any
    end

    private def self.resolve_extension_oid(raw : String?) : String?
      return nil unless raw
      return nil if NON_EXTENSION_OIDS.includes?(raw)
      return raw if raw =~ /\A\d+(\.\d+)+\z/
      EXTENSION_OID_NAMES[raw]?
    end

    private def self.slice_from_hex(hex : String) : Bytes
      cleaned = hex.strip
      bytes = Bytes.new(cleaned.size // 2)
      bytes.size.times do |i|
        bytes[i] = cleaned[i * 2, 2].to_u8(16)
      end
      bytes
    end

    # `openssl req -verify` exits 0 and prints "verify OK" exactly when
    # the request's self-signature is valid - the CLI equivalent of
    # cryptography's is_signature_valid. WHICH stream carries the
    # message is openssl-version-dependent (3.0.x prints it on stderr,
    # 3.5.x on stdout), so both are checked - a stdout-only check
    # reported every valid request as signature_valid=false on the
    # openssl 3.0 hosts (this is what broke CI's x509 spec on the
    # Ubuntu 24.04 CI container while dev machines with 3.5 passed).
    private def self.signature_valid?(pem_file : String) : Bool
      stdout_io = IO::Memory.new
      err = IO::Memory.new
      status = Process.run("openssl", ["req", "-in", pem_file, "-noout", "-verify"], output: stdout_io, error: err)
      status.success? && (stdout_io.to_s.includes?("verify OK") || err.to_s.includes?("verify OK"))
    end

    def self.run_openssl(args : Array(String)) : String?
      stdout_io = IO::Memory.new
      err = IO::Memory.new
      status = Process.run("openssl", args, output: stdout_io, error: err)
      status.success? ? stdout_io.to_s : nil
    end

    def self.der_bytes(args : Array(String)) : Bytes?
      stdout_io = IO::Memory.new
      err = IO::Memory.new
      status = Process.run("openssl", args, output: stdout_io, error: err)
      status.success? ? stdout_io.to_slice : nil
    end

    private def self.parse_version_and_signature(text : String, result : Hash(String, JSON::Any))
      if m = text.match(/Version:\s+(\d+)/)
        result["version"] = JSON::Any.new(m[1].to_i)
      end
      if m = text.match(/Signature Algorithm:\s*(\S+)/)
        result["signature_algorithm"] = JSON::Any.new(m[1])
      end
    end

    # -nameopt lname prints long names ("commonName = www.example.com"),
    # the same OpenSSL LN vocabulary the Ansible module emits through
    # cryptography's OID table.
    private def self.parse_names(names : String?, result : Hash(String, JSON::Any))
      return unless names
      subject = {} of String => JSON::Any
      subject_ordered = [] of JSON::Any
      issuer = {} of String => JSON::Any
      issuer_ordered = [] of JSON::Any
      names.each_line do |line|
        kind = line.starts_with?("subject=") ? "subject" : line.starts_with?("issuer=") ? "issuer" : nil
        next unless kind
        eq = line.index!("=")
        body = line[(eq + 1)..]
        target_ordered = kind == "subject" ? subject_ordered : issuer_ordered
        target = kind == "subject" ? subject : issuer
        parse_name_pairs(body).each do |key, value|
          target_ordered << JSON::Any.new([JSON::Any.new(key), JSON::Any.new(value)])
          target[key] = JSON::Any.new(value)
        end
      end
      result["subject"] = JSON::Any.new(subject.to_h { |k, v| {k, v} })
      result["subject_ordered"] = JSON::Any.new(subject_ordered)
      result["issuer"] = JSON::Any.new(issuer.to_h { |k, v| {k, v} })
      result["issuer_ordered"] = JSON::Any.new(issuer_ordered)
    end

    private def self.parse_name_pairs(body : String) : Array(Tuple(String, String))
      pairs = [] of Tuple(String, String)
      body.split(", ").each do |pair|
        idx = pair.index(" = ") || pair.index("=")
        next unless idx
        eq = pair.index!("=")
        key = pair[0...idx].strip
        value = pair[(eq + 1)..].strip
        pairs << {key, value}
      end
      pairs
    end

    private def self.parse_validity(dates : String?, now : Time, result : Hash(String, JSON::Any))
      return unless dates
      not_before = nil
      not_after = nil
      dates.each_line do |line|
        if line.starts_with?("notBefore=")
          not_before = parse_openssl_date(line["notBefore=".size..])
        elsif line.starts_with?("notAfter=")
          not_after = parse_openssl_date(line["notAfter=".size..])
        end
      end
      result["not_before"] = JSON::Any.new(not_before) if not_before
      result["not_after"] = JSON::Any.new(not_after) if not_after
      if na = not_after
        result["expired"] = JSON::Any.new(parse_asn1_time(na) < now)
      end
    end

    # "Apr 13 20:24:28 2019 GMT" -> "20190413202428Z", the ASN.1 TIME
    # spelling the Ansible module returns.
    private def self.parse_openssl_date(raw : String) : String
      cleaned = raw.strip
      begin
        t = Time.parse(cleaned, "%b %d %H:%M:%S %Y %Z", Time::Location::UTC)
        t.to_s("%Y%m%d%H%M%SZ")
      rescue Time::Format::Error
        cleaned
      end
    end

    private def self.parse_asn1_time(value : String) : Time
      Time.parse(value, "%Y%m%d%H%M%SZ", Time::Location::UTC)
    rescue
      Time.utc
    end

    private def self.parse_serial(serial : String?, result : Hash(String, JSON::Any))
      return unless serial
      if m = serial.match(/serial=([0-9a-fA-F]+)/i)
        hex = m[1]
        hex = hex[1..] if hex.size.odd?
        decimal = big_hex_to_decimal(hex)
        result["serial_number"] = json_int(decimal)
      end
    rescue
      # A serial wider than hex arithmetic here can handle stays absent
      # rather than wrong.
    end

    private def self.parse_extensions(text : String, result : Hash(String, JSON::Any),
                                      other_names : Array(String) = [] of String,
                                      name_encoding : String = "ignore")
      extension_section(text).try do |entries|
        entries.each do |header, body|
          critical = header.ends_with?("critical")
          name = header.sub(/:\s*critical\s*$/, "").sub(/:\s*$/, "").strip
          case name
          when "X509v3 Basic Constraints"
            list = body.split(",").map(&.strip).reject(&.empty?)
            result["basic_constraints"] = JSON::Any.new(list.sort.map { |e| JSON::Any.new(e) })
            result["basic_constraints_critical"] = JSON::Any.new(critical)
          when "X509v3 Key Usage"
            list = body.split(",").map(&.strip).reject(&.empty?).sort!
            result["key_usage"] = JSON::Any.new(list.map { |e| JSON::Any.new(e) })
            result["key_usage_critical"] = JSON::Any.new(critical)
          when "X509v3 Extended Key Usage"
            list = body.split(",").map(&.strip).reject(&.empty?).sort!
            result["extended_key_usage"] = JSON::Any.new(list.map { |e| JSON::Any.new(e) })
            result["extended_key_usage_critical"] = JSON::Any.new(critical)
          when "X509v3 Subject Alternative Name"
            # `openssl x509 -text` prints an otherName decoded ("othername:
            # UPN:..."), losing the type-id and value bytes cryptography's
            # cryptography_decode_name reports; those come from the DER.
            other_index = 0
            list = body.split(",").map(&.strip).reject(&.empty?).map do |e|
              if e.matches?(/\Aothername:/i) && (decoded = other_names[other_index]?)
                other_index += 1
                decoded
              else
                decode_name_value(decode_san_entry(e), name_encoding)
              end
            end
            result["subject_alt_name"] = JSON::Any.new(list.map { |e| JSON::Any.new(e) })
            result["subject_alt_name_critical"] = JSON::Any.new(critical)
          when "X509v3 TLS Feature", "TLS Feature", "1.3.6.1.5.5.7.1.24"
            # openssl 3 prints the feature as "status_request", older ones "Status Request"
            result["ocsp_must_staple"] = JSON::Any.new(body.includes?("status_request") || body.includes?("Status Request"))
            result["ocsp_must_staple_critical"] = JSON::Any.new(critical)
          when "Authority Information Access", "X509v3 Authority Information Access"
            # The module reports the first URI of each access method (community.crypto's
            # get_ocsp_uri / get_issuer_uri), None when the method is absent.
            lines = body.split("\n").map(&.strip)
            if ocsp = lines.find(&.starts_with?("OCSP - URI:"))
              result["ocsp_uri"] = JSON::Any.new(ocsp.lchop("OCSP - URI:"))
            end
            if issuers = lines.find(&.starts_with?("CA Issuers - URI:"))
              result["issuer_uri"] = JSON::Any.new(issuers.lchop("CA Issuers - URI:"))
            end
          when "X509v3 Subject Key Identifier"
            # ansible reports this as lowercase colon-hex, whatever case
            # the openssl text shows
            result["subject_key_identifier"] = JSON::Any.new(body.split("
").first.to_s.strip.downcase)
          when "X509v3 Authority Key Identifier"
            # openssl 3.x prints the key id as the value on the line
            # after the header, with no "keyid:" prefix (older openssl
            # prefixed it); ansible reports lowercase colon-hex either way.
            # The same text block also carries authorityCertIssuer
            # GeneralNames ("DirName:...", "DNS:...") and the
            # authorityCertSerialNumber ("serial:<colon hex bytes>").
            lines = body.split("
").map(&.strip).reject(&.empty?)
            keyid = lines.find(&.starts_with?("keyid:"))
            hex_line = lines.find(&.matches?(/\A[0-9a-fA-F]{2}(:[0-9a-fA-F]{2})+\z/))
            aki = keyid ? keyid.lchop("keyid:").strip.downcase : hex_line.try(&.downcase)
            result["authority_key_identifier"] = JSON::Any.new(aki)
            issuer_entries = [] of JSON::Any
            serial_value : JSON::Any? = nil
            lines.each do |line|
              if line.starts_with?("serial:")
                hex = line.lchop("serial:").strip.delete(':')
                serial_value = json_int(big_hex_to_decimal(hex)) unless hex.empty?
              elsif line.starts_with?("DirName:")
                issuer_entries << JSON::Any.new(format_dir_name(line.lchop("DirName:")))
              elsif line.starts_with?("keyid:") || line == hex_line
                next
              elsif line.matches?(/\A(DNS|email|URI|IP|IP Address|RID|Registered ID):/)
                issuer_entries << JSON::Any.new(decode_name_value(decode_san_entry(line), name_encoding))
              end
            end
            result["authority_cert_issuer"] = issuer_entries.empty? ? JSON::Any.new(nil) : JSON::Any.new(issuer_entries)
            result["authority_cert_serial_number"] = serial_value || JSON::Any.new(nil)
          when "X509v3 Name Constraints"
            permitted = [] of JSON::Any
            excluded = [] of JSON::Any
            target = nil
            body.split("
").map(&.strip).each do |line|
              target = permitted if line == "Permitted:"
              target = excluded if line == "Excluded:"
              next if line.empty? || line == "Permitted:" || line == "Excluded:"
              target.try(&.<<(JSON::Any.new(decode_name_value(line, name_encoding))))
            end
            result["name_constraints_permitted"] = JSON::Any.new(permitted)
            result["name_constraints_excluded"] = JSON::Any.new(excluded)
            result["name_constraints_critical"] = JSON::Any.new(critical)
          end
        end
      end
    end

    # The Ansible module renders SAN entries through cryptography's name
    # map - "IP:1.2.3.4", not openssl's "IP Address:1.2.3.4", "RID:" not
    # "Registered ID:". Everything else (DNS/email/URI) already matches.
    private def self.decode_san_entry(entry : String) : String
      entry.sub(/\AIP Address:/, "IP:").sub(/\ARegistered ID:/, "RID:")
    end

    # cryptography_decode_name's idn_rewrite argument (the module's
    # name_encoding option): "ignore" leaves values untouched, "idna" only
    # rewrites non-ASCII labels to A-labels, "unicode" decodes A-labels.
    # Applied to DNS names, the domain part of email addresses and the
    # host of URIs exactly like _adjust_idn/_adjust_idn_email/_adjust_idn_url.
    private def self.decode_name_value(entry : String, name_encoding : String) : String
      return entry if name_encoding == "ignore"
      if entry.starts_with?("DNS:")
        "DNS:#{adjust_idn_dns(entry[4..], name_encoding)}"
      elsif entry.starts_with?("email:")
        "email:#{adjust_idn_email(entry[6..], name_encoding)}"
      elsif entry.starts_with?("URI:")
        "URI:#{adjust_idn_url(entry[4..], name_encoding)}"
      else
        entry
      end
    end

    private def self.adjust_idn_dns(value : String, name_encoding : String) : String
      return value if value.empty?
      return value if name_encoding == "idna" && value.ascii_only?
      return value unless name_encoding == "idna" || name_encoding == "unicode"
      value.split('.').map do |part|
        if part.empty? || part == "*"
          part
        elsif name_encoding == "idna"
          if part.ascii_only?
            part
          else
            "xn--#{punycode_encode(part.downcase)}"
          end
        elsif part.downcase.starts_with?("xn--")
          punycode_decode(part[4..]) || part
        else
          part
        end
      end.join(".")
    end

    private def self.adjust_idn_email(value : String, name_encoding : String) : String
      idx = value.index('@')
      return value unless idx
      "#{value[0...idx]}@#{adjust_idn_dns(value[(idx + 1)..], name_encoding)}"
    end

    URL_RE = /\A([a-zA-Z][a-zA-Z0-9+.-]*:\/\/)(?:([^\/@]*)@)?(\[[^\]]+\]|[^\/:?#]+)(:\d+)?(.*)\z/

    private def self.adjust_idn_url(value : String, name_encoding : String) : String
      m = value.match(URL_RE)
      return value unless m
      userinfo = m[2]?
      host = m[3]
      host = adjust_idn_dns(host, name_encoding) unless host.starts_with?('[')
      "#{m[1]}#{userinfo ? "#{userinfo}@" : ""}#{host}#{m[4]?}#{m[5]?}"
    end

    # RFC 3492 Punycode (IDNA's A-label payload). Python's idna package
    # falls back between IDNA2008 and IDNA2003; the common label shapes
    # (Unicode -> A-label and back) are plain Punycode either way.
    private def self.punycode_encode(input : String) : String
      base = 36
      tmin = 1
      tmax = 26
      initial_bias = 72
      initial_n = 128
      codepoints = input.codepoints
      output = String::Builder.new
      b = 0
      codepoints.each do |codepoint|
        if codepoint < 0x80
          output << codepoint.chr
          b += 1
        end
      end
      h = b
      output << '-' if b > 0
      n = initial_n
      delta = 0
      bias = initial_bias
      while h < codepoints.size
        m = codepoints.select { |codepoint| codepoint >= n }.min
        delta += (m - n) * (h + 1)
        n = m
        codepoints.each do |codepoint|
          if codepoint < n
            delta += 1
          elsif codepoint == n
            q = delta
            k = base
            loop do
              t = k <= bias ? tmin : (k >= bias + tmax ? tmax : k - bias)
              break if q < t
              output << punycode_digit(t + (q - t) % (base - t))
              q = (q - t) // (base - t)
              k += base
            end
            output << punycode_digit(q)
            bias = punycode_adapt(delta, h + 1, h == b)
            delta = 0
            h += 1
          end
        end
        delta += 1
        n += 1
      end
      output.to_s
    end

    private def self.punycode_adapt(delta : Int32, numpoints : Int32, first_time : Bool) : Int32
      base = 36
      tmin = 1
      tmax = 26
      skew = 38
      damp = 700
      delta = first_time ? delta // damp : delta // 2
      delta += delta // numpoints
      k = 0
      while delta > ((base - tmin) * tmax) // 2
        delta //= (base - tmin)
        k += base
      end
      k + (((base - tmin + 1) * delta) // (delta + skew))
    end

    private def self.punycode_digit(d : Int32) : Char
      (d < 26 ? ('a'.ord + d) : ('0'.ord + d - 26)).chr
    end

    private def self.punycode_decode(input : String) : String?
      base = 36
      tmin = 1
      tmax = 26
      initial_bias = 72
      initial_n = 128
      output = [] of Int32
      idx = 0
      if dash = input.rindex('-')
        input[0...dash].each_char do |character|
          output << character.ord
          idx += 1
        end
        idx += 1
      end
      n = initial_n
      i = 0
      bias = initial_bias
      while idx < input.size
        old_i = i
        w = 1
        k = base
        loop do
          return nil if idx >= input.size
          byte = input.byte_at(idx)
          digit = punycode_digit_value(byte)
          return nil unless digit
          idx += 1
          i += digit * w
          return nil if i > 0x10ffff
          t = k <= bias ? tmin : (k >= bias + tmax ? tmax : k - bias)
          break if digit < t
          w *= base - t
          return nil if w > 0x10ffff
          k += base
        end
        bias = punycode_adapt(i - old_i, output.size + 1, old_i == 0)
        n += i // (output.size + 1)
        i %= (output.size + 1)
        return nil unless n >= 0 && n <= 0x10ffff && !(0xd800..0xdfff).includes?(n)
        output.insert(i, n)
        i += 1
      end
      String.build do |builder|
        output.each { |codepoint| builder << codepoint.chr }
      end
    rescue
      nil
    end

    private def self.punycode_digit_value(byte : UInt8) : Int32?
      return byte.to_i32 - 'a'.ord if byte >= 'a'.ord && byte <= 'z'.ord
      return byte.to_i32 - 'A'.ord if byte >= 'A'.ord && byte <= 'Z'.ord
      return byte.to_i32 - '0'.ord + 26 if byte >= '0'.ord && byte <= '9'.ord
      nil
    end

    # cryptography_decode_name's DirectoryName form: reversed attribute
    # order joined by commas, values escaped per RFC 4514.
    private def self.format_dir_name(raw : String) : String
      value = raw.starts_with?('/') ? raw[1..] : raw
      segments = [] of String
      current = String::Builder.new
      escaped = false
      value.each_char do |character|
        if escaped
          current << character
          escaped = false
        elsif character == '\\'
          escaped = true
        elsif character == '/'
          segments << current.to_s
          current = String::Builder.new
        else
          current << character
        end
      end
      last = current.to_s
      segments << last unless last.empty?
      attrs = segments.compact_map do |segment|
        eq = segment.index('=')
        next nil unless eq
        {segment[0...eq], segment[(eq + 1)..]}
      end
      attrs.reverse!
      "dirName:" + attrs.map { |key, val| "#{key}=#{dn_escape_value(val)}" }.join(",")
    end

    private def self.dn_escape_value(value : String) : String
      escaped = value.gsub("\\", "\\\\")
      [",", "+", "<", ">", ";", "\""].each do |character|
        escaped = escaped.gsub(character, "\\#{character}")
      end
      escaped = escaped.gsub("\0", "\\00")
      escaped = "\\#{escaped}" if escaped.starts_with?(' ') || escaped.starts_with?('#')
      escaped = "#{escaped[0...-1]}\\ " if escaped.ends_with?(' ')
      escaped
    end

    # cryptography_decode_name's otherName form:
    # "otherName:<type-id>;<colon-separated hex of the value TLV>". The name
    # is DER-encoded as [0] { OID, [0] EXPLICIT value }, so the value bytes
    # are the content of the inner explicit tag - the TLV cryptography hands
    # to hexlify. Read from the SAN extension's own DER (the same
    # asn1parse-derived base64 extensions_by_oid carries) rather than the
    # decoded text openssl prints.
    private def self.other_name_san_entries(cert_pem : String) : Array(String)
      entries = [] of String
      san = parse_extensions_by_oid(cert_pem)["2.5.29.17"]?.try(&.as_h?)
      encoded = san.try(&.["value"]?).try(&.as_s?)
      return entries unless encoded
      outer = read_der(Base64.decode(encoded), 0)
      return entries unless outer && outer[0] == 0x30_u8
      offset = 0
      while offset < outer[1].size
        general_name = read_der(outer[1], offset)
        break unless general_name
        if general_name[0] == 0xa0_u8 # [0] IMPLICIT OtherName
          type_id = read_der(general_name[1], 0)
          if type_id && type_id[0] == 0x06_u8 && (oid = dotted_oid(type_id[1]))
            explicit = read_der(general_name[1], type_id[2])
            if explicit && explicit[0] == 0xa0_u8
              hex = explicit[1].hexstring.chars.each_slice(2).map(&.join).join(":")
              entries << "otherName:#{oid};#{hex}"
            end
          end
        end
        offset = general_name[2]
      end
      entries
    rescue
      [] of String
    end

    # One DER TLV at *offset*: {tag byte, value bytes, next offset}. Only the
    # low-tag-number form is needed for a GeneralNames SEQUENCE; a high-tag
    # form (unused there) reports nil, which callers treat as "not ours".
    private def self.read_der(bytes : Bytes, offset : Int32) : {UInt8, Bytes, Int32}?
      return nil if offset + 2 > bytes.size
      tag = bytes[offset]
      return nil if (tag & 0x1f) == 0x1f
      length_byte = bytes[offset + 1]
      cursor = offset + 2
      length = 0
      if length_byte < 0x80
        length = length_byte.to_i
      else
        count = (length_byte & 0x7f).to_i
        return nil if count == 0 || cursor + count > bytes.size
        count.times { |i| length = (length << 8) | bytes[cursor + i].to_i32 }
        cursor += count
      end
      return nil if cursor + length > bytes.size
      {tag, bytes[cursor, length], cursor + length}
    end

    # OID value bytes ("\x2b\x06\x01\x04\x01\x824\x14\x02\x03") -> dotted
    # string; the first subidentifier packs the first two arcs.
    private def self.dotted_oid(bytes : Bytes) : String?
      arcs = [] of Int64
      value = 0_i64
      bytes.each do |byte|
        value = (value << 7) | (byte & 0x7f).to_i64
        if (byte & 0x80) == 0
          arcs << value
          value = 0_i64
        end
      end
      return nil if arcs.empty? || value != 0
      first = arcs.shift
      String.build do |str|
        str << (first // 40) << '.' << (first % 40)
        arcs.each { |arc| str << '.' << arc }
      end
    end

    # The "X509v3 extensions:" section of `openssl x509 -text`: a list of
    # (extension header, body text) pairs. The section header sits at
    # indent 8, each extension's own header at indent 12, and bodies
    # deeper still - so "one level below the section header" identifies
    # extension names reliably. A header may carry a trailing
    # " critical" marker ("X509v3 Basic Constraints: critical").
    private def self.extension_section(text : String) : Array(Tuple(String, String))?
      # certificates carry the section header "X509v3 extensions:";
      # a CSR's `openssl req -text` spells it "Requested Extensions:"
      idx = text.index("X509v3 extensions:") || text.index("Requested Extensions:")
      return nil unless idx
      section_line_start = text.rindex('\n', idx).try { |pos| pos + 1 } || 0
      name_indent = (idx - section_line_start) + 4
      marker = text.index("X509v3 extensions:") == idx ? "X509v3 extensions:" : "Requested Extensions:"
      section = text[(idx + marker.size)..]
      entries = [] of Tuple(String, String)
      current_name = nil
      current_body = IO::Memory.new
      section.each_line do |line|
        stripped = line.strip
        next if stripped.empty?
        indent = line.size - line.lstrip.size
        # Anything dedented back to the section's own level (openssl's
        # trailing "Signature Algorithm:"/"Signature Value:" block) ends
        # the extension section.
        break if indent < name_indent
        # Not every extension name carries the "X509v3 " prefix ("Authority Information
        # Access:", "TLS Feature:", "CT Precertificate SCTs:"); requiring it folded those
        # bodies into the previous extension, losing ocsp_uri/issuer_uri/ocsp_must_staple.
        is_header = indent == name_indent && stripped.matches?(/^[^:]+(: critical|:)$/)
        if is_header
          if current_name
            entries << {current_name, current_body.to_s.strip}
          end
          current_name = stripped
          current_body.clear
        elsif current_name
          current_body << stripped << "\n"
        end
      end
      if current_name
        entries << {current_name, current_body.to_s.strip}
      end
      entries
    end

    private def self.parse_public_key(pubkey_pem : String?, spki_der : Bytes?, result : Hash(String, JSON::Any))
      result["public_key"] = JSON::Any.new(pubkey_pem) if pubkey_pem
      return unless spki_der

      key_text = nil
      if pubkey_pem
        tmp = File.tempname("x509pubtxt")
        File.write(tmp, pubkey_pem)
        begin
          key_text = run_openssl(["pkey", "-pubin", "-in", tmp, "-noout", "-text"])
        ensure
          File.delete(tmp) if File.exists?(tmp)
        end
      end
      key_type, key_data = classify_public_key(key_text || "")
      result["public_key_type"] = JSON::Any.new(key_type)
      result["public_key_data"] = JSON::Any.new(key_data.to_h { |k, v| {k, v} })
    end

    # openssl's ASN1 OID short names where cryptography names the curve differently (the X9.62
    # prime curves); every other curve, secp384r1/secp521r1/brainpool* included, agrees.
    CRYPTOGRAPHY_CURVE_NAMES = {
      "prime192v1" => "secp192r1",
      "prime256v1" => "secp256r1",
    }

    # openssl spells these types in capitals ("ED25519 Private-Key:");
    # cryptography - and so every module's `type` field - uses these.
    EDWARDS_KEY_NAMES = {
      "ED25519" => "Ed25519",
      "ED448"   => "Ed448",
      "X25519"  => "X25519",
      "X448"    => "X448",
    }

    # Reads the same openssl -text shapes the Ansible module's Python
    # backend reads from cryptography objects: RSA gives size/modulus/
    # exponent, ECC gives curve/x/y/exponent_size, Ed25519/X25519 etc.
    # give an empty public_data dict.
    def self.classify_public_key(text : String) : Tuple(String, Hash(String, JSON::Any))
      data = {} of String => JSON::Any
      # openssl 3 prints the PRIVATE key's modulus lowercase
      # ("modulus:"), the PUBLIC one capitalized ("Modulus:") - both
      # mean the same field.
      if text.matches?(/modulus:/i)
        size = text.match(/(Public|Private)-Key:\s*\((\d+) bit/).try(&.[2].to_i)
        data["size"] = JSON::Any.new(size || 0) if size
        data["modulus"] = parse_hex_int_block(text, "modulus")
        if exponent = parse_exponent(text)
          data["exponent"] = exponent
        end
        return {"RSA", data}
      end
      if m = text.match(/ASN1 OID:\s*(\S+)/)
        size = text.match(/(Public|Private)-Key:\s*\((\d+) bit/).try(&.[2].to_i)
        # cryptography's curve.name, in the module's own key order (curve, x, y, exponent_size)
        data["curve"] = JSON::Any.new(CRYPTOGRAPHY_CURVE_NAMES[m[1]]? || m[1])
        if coords = parse_ec_point(text, size)
          data["x"] = coords[0]
          data["y"] = coords[1]
        end
        data["exponent_size"] = JSON::Any.new(size || 0) if size
        return {"ECC", data}
      end
      # openssl names the Edwards/montgomery types in the header of a
      # PRIVATE key's dump too ("ED25519 Private-Key:"), and both spellings
      # are the same key type to cryptography, whose names for them are the
      # ones the modules report.
      if m = text.match(/(Ed25519|Ed448|X25519|X448)\s+(?:Public|Private)-Key/i)
        return {EDWARDS_KEY_NAMES[m[1].upcase], data}
      end
      if text.includes?("DSA Public-Key") || text.includes?("DSA public key") ||
         (text.matches?(/^P:\s*$/m) && text.matches?(/^Q:\s*$/m) && text.matches?(/^G:\s*$/m))
        # OpenSSL 3 prints a DSA key without any "DSA" header (just
        # Private-Key/Public-Key plus priv:/pub:/P:/Q:/G: blocks), so the
        # parameter blocks identify the type too. The module's dict order
        # is size, p, q, g, y (community.crypto's _get_cryptography_public_key_info).
        size = text.match(/(Public|Private)-Key:\s*\((\d+) bit/).try(&.[2].to_i)
        data["size"] = JSON::Any.new(size || 0) if size
        if p = labeled_hex_value(text, "P:")
          data["p"] = p
        end
        if q = labeled_hex_value(text, "Q:")
          data["q"] = q
        end
        if g = labeled_hex_value(text, "G:")
          data["g"] = g
        end
        if y = labeled_hex_value(text, "pub:")
          data["y"] = y
        end
        return {"DSA", data}
      end
      {"unknown", data}
    end

    # The private-key half of the same text walk, shared by the
    # openssl_privatekey_info MODULE and its FILTER twin: openssl prints a
    # private key's components as the same labeled hex blocks (RSA
    # prime1/prime2/privateExponent, ECC priv:), so the private_data dict
    # the module returns under return_private_key_data is the public
    # classification plus those blocks.
    def self.classify_private_key(text : String) : Tuple(String, Hash(String, JSON::Any), Hash(String, JSON::Any))
      private_data = {} of String => JSON::Any
      key_type, public_data = classify_public_key(text)
      case key_type
      when "RSA"
        if p = labeled_hex_value(text, "prime1")
          private_data["p"] = p
        end
        if q = labeled_hex_value(text, "prime2")
          private_data["q"] = q
        end
        if d = labeled_hex_value(text, "privateExponent")
          private_data["exponent"] = d
        end
      when "DSA"
        if x = labeled_hex_value(text, "priv:")
          private_data["x"] = x
        end
      when "ECC"
        if d = labeled_hex_value(text, "priv:")
          private_data["multiplier"] = d
        end
      end
      {key_type, public_data, private_data}
    end

    private def self.parse_hex_int_block(text : String, header : String) : JSON::Any
      hex = hex_block_after(text, header)
      json_int(big_hex_to_decimal(hex))
    end

    # Public wrapper for the private-key modules: the decimal value of a
    # labeled hex block ("prime1:", "priv:", ...) as a JSON int-or-string.
    def self.labeled_hex_value(text : String, header : String) : JSON::Any?
      hex = hex_block_after(text, header)
      return nil if hex.empty?
      json_int(big_hex_to_decimal(hex))
    end

    private def self.parse_exponent(text : String) : JSON::Any?
      if m = text.match(/Exponent:\s*(\d+)/)
        JSON::Any.new(m[1].to_i)
      end
    end

    # Collects the hex lines following a labeled block ("modulus:",
    # "pub:", "prime1:") until a non-hex line ends it. openssl prints
    # the bytes colon-separated and wrapped; both are stripped here.
    private def self.hex_block_after(text : String, header : String) : String
      hex_lines = [] of String
      capture = false
      text.each_line do |line|
        stripped = line.strip
        if !capture && stripped.downcase.starts_with?(header.downcase)
          capture = true
          next
        end
        next unless capture
        # [0-9a-fA-f] is NOT "0-9, a-f, A-F": its second range A-f spans
        # every uppercase letter, so a following "P:"/"Q:"/"G:" line (DSA's
        # parameter headers) read as hex and got appended to the block above.
        break unless stripped.delete(':').matches?(/^[0-9a-fA-F]+$/)
        hex_lines << stripped.delete(':')
      end
      hex_lines.join
    end

    # The uncompressed point form (04 || X || Y) that the "pub:" hex
    # block holds for an ECC key.
    private def self.parse_ec_point(text : String, size : Int32?) : Tuple(JSON::Any, JSON::Any)?
      hex = hex_block_after(text, "pub:")
      return nil unless size && hex.size >= 2
      bytes = hex.hexbytes
      return nil unless bytes[0]? == 4
      coordinate_bytes = (size / 8).ceil.to_i
      x = bytes[1, coordinate_bytes]
      y = bytes[1 + coordinate_bytes, coordinate_bytes]
      return nil unless x.size == coordinate_bytes && y.size == coordinate_bytes
      {json_int(big_hex_to_decimal(x.hexstring)), json_int(big_hex_to_decimal(y.hexstring))}
    end
  end
end
