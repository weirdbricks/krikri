#!/usr/bin/env crystal

require "json"
require "../src/krikri/base_plugin"
require "../src/krikri/plugin_helpers/ansible_arg_validation"
require "../src/krikri/plugin_helpers/openssl_pkey"
require "../src/krikri/plugin_helpers/pem_bundle"

module Krikri
  # Minimal libcrypto bindings for native PKCS#12 parsing (the parse
  # action's own primitive - the plugin binary already links libcrypto
  # through Crystal's OpenSSL bindings). X509_free/OPENSSL_sk_num/
  # OPENSSL_sk_value are already declared in Crystal's own LibCrypto
  # (reused from there - redeclaring them under a different Crystal
  # name is a "fun redefinition" error since the clash keys on the C
  # symbol name).
  @[Link("crypto")]
  lib LibCryptoPkcs12
    fun d2i_pkcs12_bio = d2i_PKCS12_bio(LibCrypto::Bio*, Void**) : Void*
    fun pkcs12_free = PKCS12_free(Void*) : Void
    fun pkcs12_parse = PKCS12_parse(Void*, UInt8*, Void**, Void**, Void**) : Int32
    fun pem_write_bio_private_key = PEM_write_bio_PrivateKey(LibCrypto::Bio*, Void*, Void*, UInt8*, Int32, Void*, Void*) : Int32
    fun pem_write_bio_x509 = PEM_write_bio_X509(LibCrypto::Bio*, Void*) : Int32
    fun evp_pkey_free = EVP_PKEY_free(Void*) : Void
    fun bio_new_file = BIO_new_file(UInt8*, UInt8*) : LibCrypto::Bio*
    fun bio_s_mem = BIO_s_mem : LibCrypto::BioMethod*
    fun bio_new_mem_buf = BIO_new_mem_buf(UInt8*, Int32) : LibCrypto::Bio*
    fun pem_read_bio_x509 = PEM_read_bio_X509(LibCrypto::Bio*, Void**, Void*, Void*) : Void*
    fun pkcs12_create = PKCS12_create(UInt8*, UInt8*, Void*, Void*, Void*, Int32, Int32, Int32, Int32, Int32) : Void*
    fun i2d_pkcs12_bio = i2d_PKCS12_bio(LibCrypto::Bio*, Void*) : Int32
    fun sk_new_null = OPENSSL_sk_new_null : Void*
    fun sk_push = OPENSSL_sk_push(Void*, Void*) : Int32
  end

  # openssl_pkcs12 plugin (community.crypto.openssl_pkcs12) - bundles a
  # private key and its certificate into a PKCS#12 archive (`action:
  # export`), and converts one back into a PEM bundle (`action: parse`).
  #
  # Export is what the corpus uses (robertdebock.openssl / buluma.openssl
  # both export a `.p12` next to the key and cert they just generated).
  # Parse requires `src:` (the archive to read) and writes the private
  # key followed by the certificates as PEM to `path:` - the real
  # module's parse is a converter, not an info-only read.
  #
  # Differentialed against the Ansible module (community.crypto 3.1.1 on
  # ansible-core 2.21.6):
  #
  #   * the archive is written 0400 unless `mode:` says otherwise - the
  #     tightest default of any module in this family
  #   * `mode`, `filename` and `privatekey_path` are the returned keys,
  #     and `privatekey_path` only when the TASK passed it - a
  #     `privatekey_content` export names no key at all (the module's own
  #     self.privatekey_path is None there)
  #   * changing the friendly name, the key or the certificate rewrites
  #     the archive; an unchanged export is a no-op
  #   * check mode reports `changed` and NOTHING else: the module's
  #     check-mode exit builds its result from dump() before the tail
  #     that adds `mode`, and it skips check() entirely when `force` is
  #     set, so an invalid key material never fails a forced check-mode
  #     run
  #   * Pkcs.__init__ (select_backend) reads every path input and PARSES
  #     every other-certificates input before main()'s try block, so a
  #     directory or a non-certificate there is an unhandled exception in
  #     EVERY state and both modes - while certificate/private-key CONTENT
  #     is only parsed when the archive is actually generated or compared
  #     (issue #2658: the kpg round's check-mode export with a mutated
  #     `privatekey_content` failed here where real reported changed)
  #
  # Idempotency reads the existing archive back with the same
  # passphrase and compares the key, the certificate and the friendly
  # name against the sources - a PKCS#12 file is salted, so two exports
  # of identical inputs never produce identical bytes and a file
  # comparison would rewrite it on every run.
  class OpensslPkcs12Plugin < BasePlugin
    include PluginHelpers::AnsibleArgValidation

    Pkey = PluginHelpers::Pkey

    # Live-verified against ansible-core 2.21.6 (community.crypto
    # 3.1.1) via `{{ r | to_json }}` dumps and the module source (dump()
    # builds filename/privatekey_path/backup_file/pkcs12, then the shared
    # exit adds changed, then mode only when the file exists - Ansible's
    # check-mode exit happens before that tail, so a check-mode result
    # carries no mode at all). ansible_facts is controller-added;
    # warnings trails last.
    SUCCESS_KEY_ORDER = %w[
      filename privatekey_path backup_file pkcs12 changed mode ansible_facts
      failed warnings
    ]

    # The Ansible module's argument_spec (declaration order) plus the
    # file-common args its add_file_common_args=True injects (friendly_name's
    # and other_certificates' aliases are on the module keys below).
    SPEC = {
      "action"                       => [] of String,
      "other_certificates"           => ["ca_certificates"],
      "other_certificates_parse_all" => [] of String,
      "other_certificates_content"   => [] of String,
      "certificate_path"             => [] of String,
      "certificate_content"          => [] of String,
      "force"                        => [] of String,
      "friendly_name"                => ["name"],
      "encryption_level"             => [] of String,
      "iter_size"                    => [] of String,
      "maciter_size"                 => [] of String,
      "passphrase"                   => [] of String,
      "path"                         => [] of String,
      "privatekey_passphrase"        => [] of String,
      "privatekey_path"              => [] of String,
      "privatekey_content"           => [] of String,
      "state"                        => [] of String,
      "src"                          => [] of String,
      "backup"                       => [] of String,
      "return_content"               => [] of String,
      "select_crypto_backend"        => [] of String,
      "mode"                         => [] of String,
      "owner"                        => [] of String,
      "group"                        => [] of String,
      "seuser"                       => [] of String,
      "serole"                       => [] of String,
      "selevel"                      => [] of String,
      "setype"                       => [] of String,
      "attributes"                   => ["attr"],
      "unsafe_writes"                => [] of String,
    }

    # cryptography's own texts for the exception paths this module has
    # (all live-verified against community.crypto 3.1.1):
    #
    #   * other_certificates entries are parsed in the backend
    #     constructor, which main() does not wrap in a try: a directory,
    #     a missing file and a non-certificate are unhandled exceptions
    #   * generate_bytes() leaves cryptography's own ValueErrors
    #     uncaught for "no key material at all" and for a key/certificate
    #     pair that does not match, so those tasks carry the
    #     "Task failed: Module failed: <text>" chain as msg
    PEM_LOAD_ERROR            = "Unable to load PEM file. See https://cryptography.io/en/latest/faq/#why-can-t-i-import-my-pem-file for more details. MalformedFraming"
    NO_CERTIFICATE_DELIMITERS = "Valid PEM but no BEGIN CERTIFICATE/END CERTIFICATE delimiters. Are you sure this is a certificate?"
    NO_KEY_MATERIAL           = "You must supply at least one of key, cert, or cas"
    CERT_KEY_MISMATCH         = "Certificate public key and provided private key do not match"

    def execute : PluginResult
      result = run_execute
      # Ansible's argument spec marks maciter_size removed in
      # community.crypto 4.0.0 - passing it emits a controller-side
      # deprecation warning alongside ANY result (including failures),
      # live-verified vs 2.21.6. (select_crypto_backend carries the same
      # marking only from community.crypto 3.5.0, past the 3.1.1 pin.)
      if @params["maciter_size"]? && (deprecation = MACITER_DEPRECATION)
        marker = result.extra["_ansible_core_deprecations"]?
        list = marker.try(&.as_a?) || [] of JSON::Any
        list << JSON::Any.new(deprecation)
        result.extra["_ansible_core_deprecations"] = JSON::Any.new(list)
      end
      result
    end

    MACITER_DEPRECATION = "Param 'maciter_size' is deprecated. See the module docs for more information. This feature will be removed from collection 'community.crypto' version 4.0.0."

    private def run_execute : PluginResult
      if err = validate_arguments
        return err
      end

      temp_files = [] of String
      begin
        # Ansible's backend constructor (select_backend runs BEFORE the
        # base_dir check and the state dispatch) eagerly reads every
        # provided file input - certificate, then private key, then parses
        # the other certificates - and a read/parse failure there surfaces
        # as the UNHANDLED OSError/value chain ("Task failed: Module
        # failed: ..."), in every state and even in check mode.
        if error = eager_input_error
          return error
        end

        path = expand_tilde(@params["path"])
        state = @params["state"]? || "present"
        action = @params["action"]? || "export"

        # main()'s base_dir check sits between the constructor and the
        # state dispatch, so state=absent gets it too.
        base_dir = File.dirname(path)
        unless Dir.exists?(base_dir)
          return directory_error(base_dir)
        end

        return remove(path) if state == "absent"
        return parse_action(path) if action == "parse"
        execute_export(path, temp_files)
      ensure
        temp_files.each { |file| File.delete(file) rescue nil }
      end
    end

    private def check_mode? : Bool
      true?(@params["_ansible_check_mode"]?)
    end

    # Pkcs.__init__'s eager reads. certificate_path is read first, then
    # privatekey_path (a missing or unreadable file is an OSError there),
    # then every other-certificate source is parsed.
    private def eager_input_error : PluginResult?
      if (cert_path = @params["certificate_path"]?)
        if error = read_error(expand_tilde(cert_path))
          return unhandled_error(error)
        end
      end
      if (key_path = @params["privatekey_path"]?)
        if error = read_error(expand_tilde(key_path))
          return unhandled_error(error)
        end
      end
      other_certificates_error
    end

    # A Python-style OSError text for a path the module cannot read as a
    # file ("[Errno 21] Is a directory: '<path>'"), or nil when it reads.
    private def read_error(path : String) : String?
      return "[Errno 21] Is a directory: '#{path}'" if File.directory?(path)
      return "[Errno 2] No such file or directory: '#{path}'" unless File.exists?(path)
      File.open(path, "r") { |file| file.read_byte }
      nil
    rescue ex : File::Error
      errno = ex.os_error || 0
      "[Errno #{errno}] #{ex.message || "I/O error"}: '#{path}'"
    end

    # The other_certificates sources are loaded in the constructor: with
    # other_certificates_parse_all the source is split into its PEM blocks
    # (so a bundle is fine and a file with no certificate contributes
    # nothing), otherwise the whole content is loaded as ONE certificate.
    # other_certificates_content goes through the same loaders with its
    # items' text instead of a file.
    private def other_certificates_error : PluginResult?
      parse_all = true?(@params["other_certificates_parse_all"]?)
      if (content = @params["other_certificates_content"]?) && !content.empty?
        return nil if parse_all
        parse_list(content).each do |item|
          if error = certificate_pem_error(item)
            return unhandled_error(error)
          end
        end
        return nil
      end

      raw = @params["other_certificates"]?
      return nil if raw.nil? || raw.empty?
      parse_list(raw).each do |raw_path|
        path = expand_tilde(raw_path)
        if error = read_error(path)
          return unhandled_error(error)
        end
        # parse_all only loads the CERTIFICATE blocks (none is fine);
        # otherwise the whole file is loaded as one certificate.
        next if parse_all
        if error = certificate_pem_error(File.read(path))
          return unhandled_error(error)
        end
      end
      nil
    end

    # cryptography's load_pem_x509_certificate: text that is not PEM at all
    # is a framing error; PEM that holds no CERTIFICATE block is its
    # delimiters error.
    private def certificate_pem_error(text : String) : String?
      blocks = split_pem_blocks(text)
      return PEM_LOAD_ERROR if blocks.empty?
      return NO_CERTIFICATE_DELIMITERS unless blocks.any?(&.starts_with?("-----BEGIN CERTIFICATE-----"))
      nil
    end

    # community.crypto's split_pem_list: every non-blank line belongs to
    # the block a `-----BEGIN ` line most recently opened, up to and
    # including the first `-----END ` line.
    private def split_pem_blocks(text : String) : Array(String)
      blocks = [] of String
      current : Array(String)? = nil
      text.lines(chomp: false).each do |line|
        next if line.strip.empty?
        current = [] of String if line.starts_with?("-----BEGIN ")
        next if current.nil?
        current << line
        next unless line.starts_with?("-----END ")
        blocks << current.join
        current = nil
      end
      blocks
    end

    private def directory_error(base_dir : String) : PluginResult
      res = failure("The directory '#{base_dir}' does not exist or the path is not a directory")
      res.extra["name"] = JSON::Any.new(base_dir)
      res
    end

    # The "unhandled module exception" result shape Ansible 2.21 produces:
    # the fatal msg carries the full "Task failed: Module failed: <exc>"
    # chain while the error block shows the bare exception text.
    private def unhandled_error(detail : String) : PluginResult
      PluginResult.module_crash(detail)
    end

    # Pkcs.generate_bytes()'s validation half: it parses the private key,
    # loads the certificate and rejects a pair that does not match. The
    # module calls it from check() when the destination exists and from the
    # write path when it regenerates. cryptography leaves the last two
    # ValueErrors uncaught (a module crash), while an unloadable private key
    # is the module's own OpenSSLObjectError (a plain fail_json).
    private def generate_error(temp_files : Array(String)) : PluginResult?
      key_path = @params["privatekey_path"]?.try { |value| expand_tilde(value) }
      cert_path = @params["certificate_path"]?.try { |value| expand_tilde(value) }
      key_text = @params["privatekey_content"]? || key_path.try { |value| File.read(value) }
      cert_text = @params["certificate_content"]? || cert_path.try { |value| File.read(value) }

      if key_text
        pkey, load_failure = Pkey.load_checked(key_text, @params["privatekey_passphrase"]?)
        return failure(load_failure.message) if load_failure
        Pkey.free_pkey(pkey) if pkey
      end

      if cert_text
        if error = certificate_pem_error(cert_text)
          return failure(error)
        end
      end

      if key_text && cert_text
        unless key_matches_cert?(temp_files)
          return unhandled_error(CERT_KEY_MISMATCH)
        end
      elsif key_text.nil? && cert_text.nil? && other_certificates(temp_files).empty?
        # serialize_key_and_certificates with nothing to put in it.
        return unhandled_error(NO_KEY_MATERIAL)
      end
      nil
    end

    # main()'s state=present dispatch. Pkcs.check() is state-and-perms
    # first, then - for an existing archive - generate_bytes() followed by a
    # re-parse of the file on disk compared against what would be written.
    private def execute_export(path : String, temp_files : Array(String)) : PluginResult
      force = true?(@params["force"]?)
      exists = File.exists?(path)

      if check_mode?
        # `result["changed"] = force or not pkcs12.check(module)` - Python's
        # `or` never evaluates check() when force is set, so a forced
        # check-mode run parses no key material at all.
        changed = force
        unless force
          if exists
            if error = generate_error(temp_files)
              return error
            end
            changed = perms_would_change?(path) || !matches?(path, temp_files)
          else
            changed = true
          end
        end
        return result(changed, path, nil)
      end

      # Real mode: `if not check(perms_required=False) or force` - check()
      # validates an existing destination's key material on the way.
      check_ok = false
      if exists
        if error = generate_error(temp_files)
          return error
        end
        check_ok = matches?(path, temp_files)
      end
      changed = !check_ok || force

      if changed
        # The friendly-name guard sits between check() and generate_bytes()
        # in the module, so a fresh destination reaches it first.
        friendly_name = @params["friendly_name"]?
        return failure("Friendly_name is required") if friendly_name.nil? || friendly_name.empty?
        unless exists
          if error = generate_error(temp_files)
            return error
          end
        end
        return write_export(path, temp_files)
      end

      attrs_changed = apply_attrs(path)
      result(changed || attrs_changed, path, nil)
    end

    # action: parse - read the archive from `src`, write its private key
    # followed by its certificates as PEM to `path` (the Ansible module's
    # parse is a converter, not an info-only read: it produces a file).
    # Idempotency compares the desired bundle against the file's current
    # content PEM-normalized (the Ansible module compares its own
    # re-serialized PEM dump against the file's bytes, so both engines
    # settle on the same second-run "ok" and the same src-change rewrite).
    # Nothing reads `src` in check mode unless both files exist: a missing
    # source archive there is simply "changed".
    private def parse_action(path : String) : PluginResult
      src = @params["src"]?.try { |value| expand_tilde(value) }
      force = true?(@params["force"]?)

      if check_mode?
        changed = force
        unless force
          changed = if src && File.exists?(src) && File.exists?(path)
                      perms_would_change?(path) || !parse_matches?(path, src)
                    else
                      true
                    end
        end
        return result(changed, path, nil)
      end

      check_ok = File.exists?(path)
      if check_ok && !force && src && File.exists?(src) && parse_matches?(path, src)
        attrs_changed = parse_attrs(path)
        return result(attrs_changed, path, nil)
      end

      # Pkcs.parse() opens the source inside main()'s try, so an unreadable
      # archive is the module's own IOError text (not the deserialize one).
      if src && (read_failure = read_error(src))
        return failure(read_failure)
      end
      # `required_if: action=parse -> src` already guaranteed a source; the
      # module's own assertion there is unreachable.
      desired = src ? key_first_bundle(native_pkcs12_dump(src)) : nil
      return failure("Could not deserialize PKCS12 data") unless desired
      backup_file = backup(path)
      # The destination is written through a staging file and renamed over:
      # the module's write_file does the same, which is why a parse can
      # rewrite a 0400 bundle the run before it left there (opening it for
      # writing directly fails - the owner has no write bit).
      tmp = File.tempname("pkcs12-parse", dir: File.dirname(path))
      begin
        File.write(tmp, desired)
        File.rename(tmp, path)
      ensure
        File.delete(tmp) if File.exists?(tmp)
      end
      apply_owner_group_mode(path, @params["owner"]?, @params["group"]?, @params["mode"]? || "0400")
      result(true, path, backup_file)
    end

    # Native PKCS#12 parse through libcrypto (Ansible's own primitive, the
    # cryptography library's load_key_and_certificates): the private key
    # PEM (PKCS#8) followed by the certificate and every additional
    # certificate. Returns nil when the data cannot be deserialized -
    # Ansible's exact fail_json text for that is "Could not deserialize
    # PKCS12 data".
    private def native_pkcs12_dump(path : String) : String?
      bio = LibCryptoPkcs12.bio_new_file(path, "rb")
      return nil unless bio
      begin
        p12 = LibCryptoPkcs12.d2i_pkcs12_bio(bio, Pointer(Pointer(Void)).null)
        return nil unless p12
        pkey = Pointer(Void).null
        cert = Pointer(Void).null
        ca = Pointer(Void).null
        rc = LibCryptoPkcs12.pkcs12_parse(p12, passphrase, pointerof(pkey), pointerof(cert), pointerof(ca))
        LibCryptoPkcs12.pkcs12_free(p12)
        return nil unless rc == 1

        String.build do |io|
          mem = LibCrypto.BIO_new(LibCryptoPkcs12.bio_s_mem)
          begin
            # The mem BIO keeps one contiguous buffer that never shrinks
            # (BIO_reset only rewinds the write pointer, it does not
            # truncate) - so each PEM writer's contribution is read as
            # "bytes beyond what earlier writers already produced",
            # tracked by offset.
            written = 0
            if pkey && !pkey.null?
              LibCryptoPkcs12.pem_write_bio_private_key(mem, pkey, nil, nil, 0, nil, nil)
              written = bio_append_since(mem, written, io)
            end
            if cert && !cert.null?
              LibCryptoPkcs12.pem_write_bio_x509(mem, cert)
              written = bio_append_since(mem, written, io)
            end
            if ca && !ca.null?
              (0...LibCrypto.sk_num(ca)).each do |idx|
                member = LibCrypto.sk_value(ca, idx)
                next if member.null?
                LibCryptoPkcs12.pem_write_bio_x509(mem, member)
                written = bio_append_since(mem, written, io)
              end
            end
          ensure
            LibCrypto.BIO_free(mem)
            LibCryptoPkcs12.evp_pkey_free(pkey) if pkey && !pkey.null?
            LibCrypto.x509_free(cert.as(LibCrypto::X509)) if cert && !cert.null?
            if ca && !ca.null?
              (0...LibCrypto.sk_num(ca)).each do |idx|
                member = LibCrypto.sk_value(ca, idx)
                LibCrypto.x509_free(member.as(LibCrypto::X509)) unless member.null?
              end
            end
          end
        end
      end
    end

    # BIO_CTRL_INFO (3) on a mem BIO returns the whole buffer: the data
    # pointer and its total length. The bytes beyond *written* are the
    # contribution of the PEM writer that just ran.
    private def bio_append_since(mem, written : Int32, io : IO) : Int32
      ptr = Pointer(UInt8).null
      total = LibCrypto.BIO_ctrl(mem, 3, 0, pointerof(ptr))
      return written unless total > written && ptr
      io << String.new(ptr + written, total - written)
      total.to_i32
    end

    private def key_first_bundle(dump : String?) : String?
      return nil unless dump
      PluginHelpers::PemBundle.key_first(dump)
    end

    # Parse action idempotency: the PEM dump the source archive yields,
    # PEM-normalized, against the destination file's own content (the
    # module compares its re-serialized dump byte-for-byte).
    private def parse_matches?(path : String, src : String) : Bool
      desired = key_first_bundle(native_pkcs12_dump(src))
      return false unless desired
      return false unless File.exists?(path)
      normalize_pem(File.read(path)) == normalize_pem(desired)
    rescue
      false
    end

    # Pkcs.__init__ rewrites an unset `mode` to 0400 whatever the action
    # is, so a parse bundle gets export's tight default too (live-verified:
    # a parse result reports mode 0400 on the file it writes).
    private def parse_attrs(path : String) : Bool
      return false unless File.exists?(path)
      before = File.info(path).permissions.value
      apply_owner_group_mode(path, @params["owner"]?, @params["group"]?, @params["mode"]? || "0400")
      File.info(path).permissions.value != before
    rescue File::Error
      false
    end

    # Pkcs.check()'s `_check_perms` half: set_fs_attributes_if_different
    # with changed=False reports whether the destination's attributes differ
    # from the task's, and a differing destination counts as changed. Check
    # mode must never apply them (the module exits before its attribute
    # tail, which is also why a check-mode run leaves the file alone).
    private def perms_would_change?(path : String) : Bool
      desired = (@params["mode"]? || "0400").to_i?(8)
      return false unless desired
      File.exists?(path) && File.info(path).permissions.value != desired
    rescue
      false
    end

    private def write_export(path : String, temp_files : Array(String)) : PluginResult
      backup_file = backup(path)
      if error = export(path, temp_files)
        return failure(error)
      end
      apply_owner_group_mode(path, @params["owner"]?, @params["group"]?, @params["mode"]? || "0400")
      result(true, path, backup_file)
    end

    private def failure(msg : String) : PluginResult
      PluginResult.new(changed: false, failed: true, msg: msg)
    end

    # AnsibleModule validation order (ArgumentSpecValidator.validate):
    # required -> types (spec declaration order) -> choices -> required_if
    # -> mutually_exclusive -> unsupported (deferred last).
    private def validate_arguments : PluginResult?
      return missing_required_error(["path"]) unless @params["path"]?

      if error = check_numeric_and_bool_params
        return error
      end

      if error = check_choices
        return error
      end

      if (@params["action"]? || "export") == "parse" && !@params["src"]?
        return failure("action is parse but all of the following are missing: src")
      end

      if error = check_mutually_exclusive_pairs
        return error
      end

      unsupported = unsupported_param_keys(@params, SPEC)
      unless unsupported.empty?
        return unsupported_params_error("community.crypto.openssl_pkcs12", unsupported, SPEC)
      end
      nil
    end

    private def check_numeric_and_bool_params : PluginResult?
      %w[iter_size maciter_size].each do |param|
        if raw = @params[param]?
          return int_type_error(param, raw) unless raw.to_i32?
        end
      end
      %w[other_certificates_parse_all force backup return_content unsafe_writes].each do |param|
        if raw = @params[param]?
          return bool_type_error(param, raw) unless bool_convertible?(raw)
        end
      end
      nil
    end

    private def check_choices : PluginResult?
      {"action"                => %w[export parse],
       "encryption_level"      => %w[auto compatibility2022],
       "state"                 => %w[absent present],
       "select_crypto_backend" => %w[auto cryptography]}.each do |param, allowed|
        if value = @params[param]?
          unless allowed.includes?(value)
            return choices_error(param, allowed, value)
          end
        end
      end
      nil
    end

    private def check_mutually_exclusive_pairs : PluginResult?
      [%w[privatekey_path privatekey_content], %w[certificate_path certificate_content],
       %w[other_certificates other_certificates_content]].each do |pair|
        if pair.all? { |param| @params[param]? }
          return failure("parameters are mutually exclusive: #{pair.join("|")}")
        end
      end
      nil
    end

    private def remove(path : String) : PluginResult
      exists = File.exists?(path)
      backup_file = nil
      if exists && !check_mode?
        backup_file = backup(path)
        File.delete(path)
      end
      result(exists, path, backup_file)
    end

    private def passphrase : String
      @params["passphrase"]? || ""
    end

    private def export(path : String, temp_files : Array(String) = [] of String) : String?
      privatekey_path = @params["privatekey_path"]?.try { |value| expand_tilde(value) }
      certificate_path = @params["certificate_path"]?.try { |value| expand_tilde(value) }
      if privatekey_path.nil? && (content = @params["privatekey_content"]?)
        privatekey_path = write_temp_content(temp_files, content)
      end
      if certificate_path.nil? && (content = @params["certificate_content"]?)
        certificate_path = write_temp_content(temp_files, content)
      end
      unless privatekey_path
        # cryptography serializes a certificate-only (or CA-only) archive;
        # `openssl pkcs12 -export` refuses without -inkey, so that shape is
        # built with PKCS12_create - the primitive the CLI itself calls.
        return export_without_key(path, certificate_path, temp_files)
      end

      tmp = File.tempname("pkcs12", dir: File.dirname(path))
      begin
        File.write(tmp, "")
        File.chmod(tmp, 0o600)

        args = ["pkcs12", "-export", "-out", tmp, "-inkey", privatekey_path,
                "-passout", "pass:#{passphrase}"]
        args.concat(["-in", certificate_path]) if certificate_path
        if (name = @params["friendly_name"]?) && !name.empty?
          args.concat(["-name", name])
        end
        if (other = other_certificates(temp_files)) && !other.empty?
          other.each { |certificate| args.concat(["-certfile", certificate]) }
        end
        if (key_passphrase = @params["privatekey_passphrase"]?) && !key_passphrase.empty?
          args.concat(["-passin", "pass:#{key_passphrase}"])
        end

        if error = run_openssl(args)
          return error
        end
        File.rename(tmp, path)
        nil
      ensure
        File.delete(tmp) if File.exists?(tmp)
      end
    end

    # A PKCS#12 with no private key in it: only certificates and/or CA
    # certificates. PKCS12_create takes the leaf certificate plus the stack
    # of extra ones and writes DER to a file BIO.
    private def export_without_key(path : String, certificate_path : String?, temp_files : Array(String)) : String?
      certs = certificate_path ? load_certificates(File.read(certificate_path), all: false) : [] of Void*
      return "openssl pkcs12 failed: unable to load the certificate" if certificate_path && certs.empty?

      cas = [] of Void*
      other_certificates(temp_files).each do |entry|
        loaded = load_certificates(File.read(entry), all: true?(@params["other_certificates_parse_all"]?))
        return "openssl pkcs12 failed: unable to load #{entry}" if loaded.empty?
        cas.concat(loaded)
      end

      stack = Pointer(Void).null
      unless cas.empty?
        stack = LibCryptoPkcs12.sk_new_null
        cas.each { |entry| LibCryptoPkcs12.sk_push(stack, entry) }
      end

      name = @params["friendly_name"]?
      name = nil if name.nil? || name.empty?
      name_ptr = name ? name.to_unsafe.as(UInt8*) : Pointer(UInt8).null
      p12 = LibCryptoPkcs12.pkcs12_create(
        passphrase.empty? ? Pointer(UInt8).null : passphrase.to_unsafe.as(UInt8*),
        name_ptr,
        Pointer(Void).null,
        certs.first? || Pointer(Void).null,
        stack, 0, 0, 0, 0, 0)
      if p12.null?
        # PKCS12_add_cert's reference handling differs across OpenSSL majors,
        # so the handles are only released where they are provably ours.
        (certs + cas).each { |cert| LibCrypto.x509_free(cert.as(LibCrypto::X509)) }
        return "openssl pkcs12 failed: could not create the archive"
      end

      tmp = File.tempname("pkcs12", dir: File.dirname(path))
      begin
        bio = LibCryptoPkcs12.bio_new_file(tmp, "wb")
        return "openssl pkcs12 failed: could not write the archive" if bio.null?
        begin
          if LibCryptoPkcs12.i2d_pkcs12_bio(bio, p12) <= 0
            return "openssl pkcs12 failed: could not serialize the archive"
          end
        ensure
          LibCrypto.BIO_free(bio)
        end
        File.chmod(tmp, 0o600)
        File.rename(tmp, path)
      ensure
        LibCryptoPkcs12.pkcs12_free(p12)
        File.delete(tmp) if File.exists?(tmp)
      end
      nil
    end

    # Every X509 the PEM text holds (or just the first one), as opaque
    # handles the archive writer owns.
    private def load_certificates(text : String, all : Bool) : Array(Void*)
      certs = [] of Void*
      bio = LibCryptoPkcs12.bio_new_mem_buf(text.to_slice.to_unsafe.as(UInt8*), text.bytesize)
      return certs if bio.null?
      begin
        loop do
          cert = LibCryptoPkcs12.pem_read_bio_x509(bio, nil, nil, nil)
          break if cert.null?
          certs << cert
          break unless all
        end
      ensure
        LibCrypto.BIO_free(bio)
      end
      certs
    end

    # --- idempotency -----------------------------------------------------

    private def matches?(path : String, temp_files : Array(String) = [] of String) : Bool
      dump = dump_pkcs12(path)
      return false unless dump

      return false unless friendly_name_matches?(dump)
      return false unless key_matches_archive?(dump, temp_files)
      return false unless certificate_matches?(dump)
      return false unless other_certificates_match?(dump, temp_files)

      true
    rescue
      false
    end

    private def friendly_name_matches?(dump : String) : Bool
      if (name = @params["friendly_name"]?) && !name.empty?
        return dump.includes?("friendlyName: #{name}")
      end
      true
    end

    private def key_matches_archive?(dump : String, temp_files : Array(String)) : Bool
      key_in_archive = extract_block(dump, "PRIVATE KEY")
      return false unless key_in_archive
      key_on_disk = normalized_key(temp_files)
      return false unless key_on_disk && normalize_pem(key_in_archive) == key_on_disk
      true
    end

    private def certificate_matches?(dump : String) : Bool
      certificate_path = @params["certificate_path"]?.try { |value| expand_tilde(value) }
      return true unless certificate_path
      certificate_in_archive = extract_block(dump, "CERTIFICATE")
      return false unless certificate_in_archive
      normalize_pem(certificate_in_archive) == normalize_pem(File.read(certificate_path))
    end

    private def other_certificates_match?(dump : String, temp_files : Array(String)) : Bool
      if (other = other_certificates(temp_files)) && !other.empty?
        archive_certs = dump.scan(/-----BEGIN CERTIFICATE-----.*?-----END CERTIFICATE-----/m).map(&.[0])
        return archive_certs.size >= other.size
      end
      true
    end

    # `-nodes` dumps the key unencrypted, so the archive's copy can be
    # compared against the source key regardless of how either side is
    # encrypted at rest.
    private def dump_pkcs12(path : String) : String?
      stdout_io = IO::Memory.new
      err = IO::Memory.new
      status = Process.run("openssl",
        ["pkcs12", "-in", path, "-nodes", "-passin", "pass:#{passphrase}"],
        output: stdout_io, error: err)
      status.success? ? stdout_io.to_s : nil
    end

    # The archive always holds the key in PKCS#8 form, while the source
    # file may be PKCS#1 - so both sides are canonicalized through
    # `openssl pkey` before comparison rather than compared as text.
    private def normalized_key(temp_files : Array(String)) : String?
      privatekey_path = @params["privatekey_path"]?.try { |value| expand_tilde(value) }
      if privatekey_path.nil? && (content = @params["privatekey_content"]?)
        privatekey_path = write_temp_content(temp_files, content)
      end
      return nil unless privatekey_path
      args = ["pkey", "-in", privatekey_path]
      if (key_passphrase = @params["privatekey_passphrase"]?) && !key_passphrase.empty?
        args.concat(["-passin", "pass:#{key_passphrase}"])
      end
      stdout_io = IO::Memory.new
      err = IO::Memory.new
      status = Process.run("openssl", args, output: stdout_io, error: err)
      return nil unless status.success?
      normalize_pem(stdout_io.to_s)
    end

    # cryptography's serialize_key_and_certificates compares the
    # certificate's public key against the private key's; both sides go
    # through openssl so a PKCS#1 source key and a PKCS#8 one compare equal.
    private def key_matches_cert?(temp_files : Array(String)) : Bool
      privatekey_path = @params["privatekey_path"]?.try { |value| expand_tilde(value) }
      certificate_path = @params["certificate_path"]?.try { |value| expand_tilde(value) }
      if privatekey_path.nil? && (content = @params["privatekey_content"]?)
        privatekey_path = write_temp_content(temp_files, content)
      end
      if certificate_path.nil? && (content = @params["certificate_content"]?)
        certificate_path = write_temp_content(temp_files, content)
      end
      return true unless privatekey_path && certificate_path

      key_args = ["pkey", "-in", privatekey_path, "-pubout"]
      if (key_passphrase = @params["privatekey_passphrase"]?) && !key_passphrase.empty?
        key_args.concat(["-passin", "pass:#{key_passphrase}"])
      end
      key_pub = openssl_out(key_args)
      cert_pub = openssl_out(["x509", "-in", certificate_path, "-pubkey", "-noout"])
      return false unless key_pub && cert_pub
      normalize_pem(key_pub) == normalize_pem(cert_pub)
    end

    private def openssl_out(args : Array(String)) : String?
      stdout_io = IO::Memory.new
      err = IO::Memory.new
      status = Process.run("openssl", args, output: stdout_io, error: err)
      status.success? ? stdout_io.to_s : nil
    end

    private def normalize_pem(text : String) : String
      text.lines.map(&.strip).reject(&.empty?).join("\n")
    end

    private def extract_block(text : String, kind : String) : String?
      start_marker = text.index("-----BEGIN #{kind}-----")
      # A PKCS#8 key in the dump is "-----BEGIN PRIVATE KEY-----", but an
      # archive written elsewhere may hold an "ENCRYPTED PRIVATE KEY" or
      # an "RSA PRIVATE KEY" block instead.
      start_marker ||= text.index(/-----BEGIN [A-Z0-9 ]*#{kind}-----/)
      return nil unless start_marker

      end_marker = text.index("-----END", start_marker)
      return nil unless end_marker
      line_end = text.index('\n', end_marker) || text.size
      text[start_marker...line_end]
    end

    # other_certificates_content entries are PEM texts - materialized to
    # temp files so `openssl pkcs12 -certfile` can consume them like the
    # path-based variant.
    private def other_certificates(temp_files : Array(String)) : Array(String)
      if (content_list = @params["other_certificates_content"]?) && !content_list.empty?
        entries = parse_list(content_list)
        return entries.map { |pem| write_temp_content(temp_files, pem) }
      end
      raw = @params["other_certificates"]?
      return [] of String if raw.nil? || raw.empty?
      parse_list(raw).map { |path| expand_tilde(path) }
    end

    # check_type_list semantics (a plain string is comma-split, no JSON
    # probing).
    private def parse_list(raw : String) : Array(String)
      case value = (JSON.parse(raw) rescue nil).try(&.raw)
      when Array
        value.map { |v| v.as_s? ? v.as_s : v.to_s }
      when String
        value.split(",").map(&.strip).reject(&.empty?)
      when Nil
        raw.split(",").map(&.strip).reject(&.empty?)
      else
        [value.to_s]
      end
    end

    private def write_temp_content(temp_files : Array(String), content : String) : String
      file = File.tempname("pkcs12-content")
      File.write(file, content)
      temp_files << file
      file
    end

    # --- reporting --------------------------------------------------------

    # Pkcs.dump() plus the shared exit tail: `mode` is added only when the
    # file exists AND the module did not take its check-mode exit (that
    # exit builds the result from dump() alone), and it is the file's own
    # mode, not the requested one.
    private def result(changed : Bool, path : String, backup_file : String?) : PluginResult
      res = PluginResult.new(changed: changed, failed: false, msg: "", key_order: SUCCESS_KEY_ORDER)
      res.extra["filename"] = JSON::Any.new(path)
      if (privatekey_path = @params["privatekey_path"]?)
        # The path argument type expands `~` before the module ever sees it,
        # so the echoed value is the expanded one.
        res.extra["privatekey_path"] = JSON::Any.new(expand_tilde(privatekey_path))
      end
      res.extra["backup_file"] = JSON::Any.new(backup_file) if backup_file
      if true?(@params["return_content"]?)
        # dump() always carries the key when return_content is set - a file
        # that does not exist (check mode, state=absent) is null.
        content = File.exists?(path) ? Base64.strict_encode(File.read(path)) : nil
        res.extra["pkcs12"] = JSON::Any.new(content)
      end
      unless check_mode?
        res.extra["mode"] = JSON::Any.new(file_mode(path)) if File.exists?(path)
      end
      res
    end

    private def file_mode(path : String) : String
      "%04o" % File.info(path).permissions.value
    rescue
      "0400"
    end

    private def apply_attrs(path : String) : Bool
      return false unless File.exists?(path)
      before = File.info(path).permissions.value
      apply_owner_group_mode(path, @params["owner"]?, @params["group"]?, @params["mode"]? || "0400")
      File.info(path).permissions.value != before
    rescue File::Error
      false
    end

    private def run_openssl(args : Array(String)) : String?
      stdout_io = IO::Memory.new
      err = IO::Memory.new
      status = Process.run("openssl", args, output: stdout_io, error: err)
      return nil if status.success?
      "openssl pkcs12 failed: #{err.to_s.strip}"
    end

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

plugin = Krikri::OpensslPkcs12Plugin.new(config)
plugin.run
