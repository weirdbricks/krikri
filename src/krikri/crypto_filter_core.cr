require "json"
require "./plugin_helpers/x509_cert_info"

# community.crypto's content-only FILTER plugins: `split_pem`,
# `x509_certificate_info` and `openssl_privatekey_info`. Every one of them
# takes PEM TEXT and answers from it alone, so unlike the collection's
# module plugins there is nothing to upload to a target - they run on the
# controller, inside `{{ }}` rendering.
#
# aalaesar.deploy_ssl_certificate (issue #2240) is the role that exposed
# the gap: it pipes `lookup('file', ...)` output through `split_pem` and
# the two info filters and compares the certificate's and the key's
# `public_key_fingerprints.sha512`. Without the names registered, the
# whole expression died as "No filter named
# 'community.crypto.x509_certificate_info'." while real ansible - which
# installed the role's declared community.crypto - failed further in, in
# the `lookup('file', ...)` the filters never got to run.
#
# The values themselves come from the SAME X509CertInfo helper the
# `x509_certificate_info`/`openssl_privatekey_info` MODULES already use,
# and the field sets were captured live from community.crypto 3.1.1 /
# ansible-core 2.21.6 (a self-signed RSA cert and its key, dumped through
# `| to_json`). Two differences from the module output are deliberate and
# come from the real filters themselves: the certificate filter returns
# the info dict WITHOUT the module's `valid_at`/`failed`/`changed`/
# `warnings` bookkeeping, and the key filter returns only
# public_key/public_key_fingerprints/type/public_data (no can_load_key,
# can_parse_key, key_is_consistent or private_data).
module Krikri
  module CryptoFilterCore
    extend self

    # The real certificate filter's own key insertion order - the same
    # order the module emits, minus its valid_at/failed/changed/warnings
    # tail. Field order is observable: it is what `| to_json` prints.
    X509_INFO_KEY_ORDER = %w[
      signature_algorithm subject subject_ordered issuer issuer_ordered
      version key_usage key_usage_critical extended_key_usage
      extended_key_usage_critical basic_constraints basic_constraints_critical
      ocsp_must_staple ocsp_must_staple_critical subject_alt_name
      subject_alt_name_critical not_before not_after expired public_key
      public_key_type public_key_data public_key_fingerprints fingerprints
      subject_key_identifier authority_key_identifier authority_cert_issuer
      authority_cert_serial_number serial_number extensions_by_oid ocsp_uri
      issuer_uri
    ]

    # What cryptography's PEM loader answers for text that is not a PEM
    # object at all (captured live: `'junk' | community.crypto.
    # x509_certificate_info`). The cryptography exception class name rides
    # in the message, so the whole string is kept verbatim.
    PEM_LOAD_ERROR = "Unable to load PEM file. See https://cryptography.io/en/latest/faq/#why-can-t-i-import-my-pem-file for more details. MalformedFraming"

    # community.crypto's split_pem_list: every non-blank line belongs to
    # the block a `-----BEGIN ` line most recently opened, up to and
    # including the first `-----END ` line; blank lines and anything
    # outside a block (comments, junk) are dropped. A second `-----BEGIN `
    # inside an unterminated block restarts it, exactly like the Python
    # loop's `current = []`.
    def split_pem(text : String) : Array(String)
      result = [] of String
      current : Array(String)? = nil
      text.lines(chomp: false).each do |line|
        next if line.strip.empty?
        current = [] of String if line.starts_with?("-----BEGIN ")
        next if current.nil?
        current << line
        next unless line.starts_with?("-----END ")
        result << current.join
        current = nil
      end
      result
    end

    def x509_certificate_info(cert_pem : String) : Hash(String, JSON::Any)?
      info = X509CertInfo.parse(cert_pem)
      return nil unless info
      ordered(info, X509_INFO_KEY_ORDER)
    end

    # The key half: `openssl pkey` reads the private key, the same CLI
    # backend the openssl_privatekey_info module uses, so the two surfaces
    # cannot disagree about a key. `private_data` rides last, only when
    # the filter is asked for it - the module's own key order.
    def openssl_privatekey_info(key_pem : String, passphrase : String?,
                                return_private_key_data : Bool = false) : Hash(String, JSON::Any)?
      key_file = File.tempname("pkeyfilter")
      File.write(key_file, key_pem)
      begin
        args = ["pkey", "-in", key_file]
        args = args + ["-passin", "pass:#{passphrase}"] if passphrase
        return nil unless X509CertInfo.run_openssl(args + ["-noout"])

        pub_pem = X509CertInfo.run_openssl(args + ["-pubout"])
        spki_der = X509CertInfo.der_bytes(args + ["-pubout", "-outform", "DER"])
        text = X509CertInfo.run_openssl(args + ["-noout", "-text"])
        return nil unless text

        key_type, public_data, private_data = X509CertInfo.classify_private_key(text)
        info = {} of String => JSON::Any
        info["public_key"] = JSON::Any.new(pub_pem) if pub_pem
        info["public_key_fingerprints"] = X509CertInfo.fingerprints_any(spki_der) if spki_der
        info["type"] = JSON::Any.new(key_type)
        info["public_data"] = JSON::Any.new(public_data.to_h { |name, value| {name, value} })
        if return_private_key_data
          info["private_data"] = JSON::Any.new(private_data.to_h { |name, value| {name, value} })
        end
        info
      ensure
        File.delete(key_file) if File.exists?(key_file)
      end
    end

    private def ordered(info : Hash(String, JSON::Any), order : Array(String)) : Hash(String, JSON::Any)
      result = {} of String => JSON::Any
      order.each do |key|
        value = info[key]?
        result[key] = value if value
      end
      info.each do |key, value|
        result[key] = value unless result.has_key?(key)
      end
      result
    end
  end
end
