#!/usr/bin/env crystal

require "json"
require "../src/krikri/base_plugin"
require "../src/krikri/plugin_helpers/ansible_arg_validation"
require "../src/krikri/plugin_helpers/openssl_pkey"

module Krikri
  # Minimal libcrypto bindings for native DH parameter generation (the
  # cryptography-library backend's own primitive - the plugin binary
  # already links libcrypto through Crystal's OpenSSL bindings). The BIO
  # and ERR functions live in the shared openssl_pkey helper's
  # LibCryptoPkey block; only the DH-specific symbols are declared here.
  @[Link("crypto")]
  lib LibCryptoPki
    type DH = Void*

    fun dh_new = DH_new : DH*
    fun dh_free = DH_free(DH*) : Void
    fun dh_generate_parameters_ex = DH_generate_parameters_ex(DH*, Int32, Int32, Void*) : Int32
    fun dh_bits = DH_bits(DH*) : Int32
    fun dh_check = DH_check(DH*, Int32*) : Int32
    fun dh_set_length = DH_set_length(DH*, LibC::Long) : Int32
    fun pem_write_bio_dhparams = PEM_write_bio_DHparams(LibCrypto::Bio*, DH*) : Int32
    fun pem_read_bio_dhparams = PEM_read_bio_DHparams(LibCrypto::Bio*, Void**, Void*, Void*) : DH*
  end

  # openssl_dhparam plugin (community.crypto.openssl_dhparam) - generates
  # OpenSSL Diffie-Hellman parameters. Both of the Ansible module's backends
  # run natively through libcrypto (the library the `openssl` CLI itself
  # shells out to), so generation works on hosts without the CLI binary:
  #
  #   * the `cryptography` backend mirrors cryptography's own dh
  #     generate_parameters (PKCS#3 params, generator 2, PEM-encoded -
  #     byte-compatible with both real backends' output)
  #   * the `openssl` backend reproduces the CLI invocation the real
  #     module makes, including the exact stderr text the module passes
  #     to fail_json when generation fails (see #generate)
  #
  # Parameters: path (required), size (default 4096), state (present/
  # absent, default present), force, backup, owner/group/mode,
  # check_mode. select_crypto_backend/return_content are accepted.
  class OpensslDhparamPlugin < BasePlugin
    include PluginHelpers::AnsibleArgValidation

    # The Ansible module's argument_spec plus the file-common args its
    # add_file_common_args=True injects (the only alias is
    # attributes->attr).
    SPEC = {
      "state"                 => [] of String,
      "size"                  => [] of String,
      "force"                 => [] of String,
      "path"                  => [] of String,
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

    # Live-verified against ansible-core 2.21.6 (community.crypto 3.1.1):
    # dump() always reports size/filename/changed, adds backup_file when a
    # backup was taken and dhparams (the file's content, or null when it is
    # absent) when return_content is true. exit_json here carries no msg -
    # a successful openssl_dhparam result has no such key at all.
    SUCCESS_KEY_ORDER = %w[size filename changed backup_file dhparams failed warnings]

    def execute : PluginResult
      if err = validate_arguments
        return err
      end

      path = expand_tilde(@params["path"])
      state = @params["state"]? || "present"
      size = @params["size"]?.try(&.to_i) || 4096
      force = true?(@params["force"]?)
      check_mode = true?(@params["_ansible_check_mode"]?)

      base_dir = File.dirname(path)
      unless Dir.exists?(base_dir)
        # The real module's pre-generation isdir check fail_json's with
        # name=base_dir beside the msg (openssl_dhparam.py), so the failure
        # JSON carries a "name" key too.
        return PluginResult.new(changed: false, failed: true,
          msg: "The directory '#{base_dir}' does not exist or the file is not a directory",
          name: base_dir)
      end

      if state == "absent"
        return remove(path, size, check_mode)
      end

      # Real backend selection (state=present): auto prefers the
      # cryptography library, then the openssl binary, then fails; an
      # explicit cryptography backend asserts the library version. The
      # cryptography backend's generate is what surfaces the "DH
      # key_size must be at least 512 bits" ValueError for undersized
      # params - as an UNHANDLED module exception (the fatal msg carries
      # the full "Task failed: Module failed: " chain, live-verified vs
      # 2.19.11). The explicit `openssl` backend takes the CLI-emulating
      # path below (Ansible's DHParameterOpenSSL shells out to the binary;
      # here the same libcrypto call runs natively so hosts without the
      # CLI behave identically).
      backend = @params["select_crypto_backend"]? || "auto"
      can_use_cryptography = cryptography_available?
      can_use_openssl = binary_available?("openssl")
      if backend == "auto"
        backend = can_use_cryptography ? "cryptography" : (can_use_openssl ? "openssl" : "auto")
        if backend == "auto"
          return unhandled_error("Cannot detect either the required Python library cryptography (>= #{MIN_CRYPTOGRAPHY_VERSION}) or the OpenSSL binary openssl")
        end
      end

      valid = !force && File.exists?(path) && params_valid?(path, size)

      if valid
        # check() only COMPARES the file-common attributes in check mode;
        # set_fs_attributes_if_different is a no-op there, so a check run
        # reports the drift without chmod/chown-ing the destination.
        changed = check_mode ? check_mode_attrs_differ?(path, File.info(path)) : apply_attrs(path)
        return success_result(changed, path, size)
      end

      return success_result(true, path, size) if check_mode

      if backend == "cryptography"
        # cryptography's dh.generate_parameters raises ValueError for
        # key_size < 512; Ansible's module body doesn't catch it, so the
        # msg carries the full unhandled-exception chain.
        return unhandled_error("DH key_size must be at least 512 bits") if size < 512
        return generate_native(path, size)
      end

      generate(path, size)
    end

    MIN_CRYPTOGRAPHY_VERSION = "3.3"

    # The "unhandled module exception" result shape Ansible 2.19 produces:
    # the fatal msg carries the full "Task failed: Module failed: <exc>"
    # chain while the error block shows the bare exception text.
    private def unhandled_error(detail : String) : PluginResult
      PluginResult.module_crash(detail)
    end

    # cryptography's dh.generate_parameters equivalent, natively through
    # libcrypto (the openssl CLI's own library): PKCS#3 params, generator
    # 2, PEM-encoded - byte-compatible with both real backends' output.
    private def generate_native(path : String, size : Int32) : PluginResult
      dh = LibCryptoPki.dh_new
      raise "DH_new failed" if dh.null?
      rc = LibCryptoPki.dh_generate_parameters_ex(dh, size, 2, nil)
      if rc != 1
        LibCryptoPki.dh_free(dh)
        return PluginResult.new(changed: false, failed: true, msg: "DH key generation failed")
      end

      # cryptography's PKCS#3 parameter_bytes has no optional
      # privateValueLength field; OpenSSL's PEM writer emits one whenever
      # DH_generate_parameters_ex left a nonzero length on the object
      # (125 bits for 512-bit params). Clear it so the default
      # (cryptography) backend's file matches real's, while the explicit
      # openssl backend below keeps it as the CLI does.
      LibCryptoPki.dh_set_length(dh, 0)

      bio = LibCrypto.BIO_new(PluginHelpers::LibCryptoPkey.bio_s_mem)
      raise "BIO_new failed" if bio.null?
      begin
        rc = LibCryptoPki.pem_write_bio_dhparams(bio, dh)
        if rc != 1
          return PluginResult.new(changed: false, failed: true, msg: "DH key generation failed")
        end
        ptr = Pointer(UInt8).null
        len = LibCrypto.BIO_ctrl(bio, BIO_CTRL_INFO, 0, pointerof(ptr))
        pem = String.new(ptr, len)
      ensure
        LibCrypto.BIO_free(bio)
        LibCryptoPki.dh_free(dh)
      end

      backup_file = backup(path)
      write_generated(path, pem)
      apply_attrs(path)
      success_result(true, path, size, backup_file)
    end

    BIO_CTRL_INFO = 3

    private def cryptography_available? : Bool
      min_tuple = MIN_CRYPTOGRAPHY_VERSION.split('.').map(&.to_i).join(", ")
      ["python3", "python"].each do |interpreter|
        next unless Process.find_executable(interpreter)
        probe = "import cryptography\n" \
                "parts = cryptography.__version__.split('.')\n" \
                "print('yes' if (int(parts[0]), int(parts[1])) >= (#{min_tuple}) else 'no')"
        io = IO::Memory.new
        status = Process.run(interpreter, {"-c", probe}, output: io, error: Process::Redirect::Close)
        next unless status.success?
        return io.to_s.strip == "yes"
      end
      false
    end

    private def binary_available?(name : String) : Bool
      !!Process.find_executable(name)
    end

    # AnsibleModule validation order (ArgumentSpecValidator.validate):
    # required -> types (spec declaration order) -> choices ->
    # unsupported (deferred last). No required_together/required_if/
    # mutually_exclusive on this module.
    private def validate_arguments : PluginResult?
      return missing_required_error(["path"]) unless @params["path"]?

      if raw = @params["size"]?
        return int_type_error("size", raw) unless raw.to_i32?
      end
      %w[force backup return_content unsafe_writes].each do |param|
        if raw = @params[param]?
          return bool_type_error(param, raw) unless bool_convertible?(raw)
        end
      end

      if value = @params["state"]?
        unless %w[absent present].includes?(value)
          return choices_error("state", %w[absent present], value)
        end
      end
      if value = @params["select_crypto_backend"]?
        unless %w[auto cryptography openssl].includes?(value)
          return choices_error("select_crypto_backend", %w[auto cryptography openssl], value)
        end
      end

      unsupported = unsupported_param_keys(@params, SPEC)
      unless unsupported.empty?
        return unsupported_params_error("community.crypto.openssl_dhparam", unsupported, SPEC)
      end
      nil
    end

    private def remove(path : String, size : Int32, check_mode : Bool) : PluginResult
      exists = File.exists?(path)
      # check() reports the would-be removal without touching a file or
      # taking a backup (the real module returns from its check branch
      # before remove()). dump() still reads the current file for
      # return_content, hence the content on this result.
      return success_result(exists, path, size) if check_mode
      return success_result(false, path, size) unless exists

      backup_file = backup(path)
      begin
        File.delete(path)
      rescue ex : File::Error
        return PluginResult.new(changed: false, failed: true, msg: ex.message || "Failed to remove #{path}")
      end
      success_result(true, path, size, backup_file)
    end

    # Mirrors DHParameterOpenSSL#_check_params_valid, natively: parse the
    # PEM DH params with libcrypto (what `openssl dhparam -check -text
    # -noout -in <path>` does), compare the parsed bit length with the
    # requested size, and reject on any DH_check warning - the CLI prints
    # those as WARNING lines and the Ansible module treats any WARNING in
    # either stream as invalid.
    private def params_valid?(path : String, size : Int32) : Bool
      dh = read_dhparams(path)
      return false unless dh

      bits = LibCryptoPki.dh_bits(dh)
      codes = uninitialized Int32
      rc = LibCryptoPki.dh_check(dh, pointerof(codes))
      LibCryptoPki.dh_free(dh)
      return false unless rc == 1
      return false if codes != 0

      bits == size
    rescue
      false
    end

    private def read_dhparams(path : String) : LibCryptoPki::DH*
      bio = LibCrypto.BIO_new(PluginHelpers::LibCryptoPkey.bio_s_mem)
      raise "BIO_new failed" if bio.null?
      begin
        slice = File.read(path).to_slice
        mem = PluginHelpers::LibCryptoPkey.bio_new_mem_buf(slice.to_unsafe, slice.size)
        return Pointer(LibCryptoPki::DH).null if mem.null?
        LibCryptoPki.pem_read_bio_dhparams(mem, nil, nil, nil)
      ensure
        LibCrypto.BIO_free(bio)
      end
    rescue
      Pointer(LibCryptoPki::DH).null
    end

    # The real `openssl` backend shells out to `openssl dhparam -out
    # <tmp> <size>` and hands fail_json the process's stderr verbatim on
    # failure. This is the same libcrypto call the CLI makes, run
    # natively, plus the stderr text reconstructed byte-for-byte: the
    # progress line, the CLI's own failure line, then the drained error
    # queue in ERR_print_errors format (its 12-hex prefix is the printing
    # thread's id - a per-process value, masked in byte-parity
    # comparisons). The error code, lib, function, reason and file:line
    # all come from the same libcrypto real links, so they match.
    private def generate(path : String, size : Int32) : PluginResult
      dh = LibCryptoPki.dh_new
      raise "DH_new failed" if dh.null?
      PluginHelpers::LibCryptoPkey.err_clear_error
      rc = LibCryptoPki.dh_generate_parameters_ex(dh, size, 2, nil)
      if rc != 1
        LibCryptoPki.dh_free(dh)
        return PluginResult.new(changed: false, failed: true, msg: cli_failure_stderr(size))
      end

      bio = LibCrypto.BIO_new(PluginHelpers::LibCryptoPkey.bio_s_mem)
      raise "BIO_new failed" if bio.null?
      begin
        rc = LibCryptoPki.pem_write_bio_dhparams(bio, dh)
        if rc != 1
          return PluginResult.new(changed: false, failed: true, msg: "DH key generation failed")
        end
        ptr = Pointer(UInt8).null
        len = LibCrypto.BIO_ctrl(bio, BIO_CTRL_INFO, 0, pointerof(ptr))
        pem = String.new(ptr, len)
      ensure
        LibCrypto.BIO_free(bio)
        LibCryptoPki.dh_free(dh)
      end

      backup_file = backup(path)
      write_generated(path, pem)
      apply_attrs(path)
      success_result(true, path, size, backup_file)
    end

    private def cli_failure_stderr(size : Int32) : String
      String.build do |str|
        str << "Generating DH parameters, #{size} bit long safe prime\n"
        str << "dhparam: Generating DH key parameters failed\n"
        str << err_print_output
      end
    end

    private def err_print_output : String
      bio = LibCrypto.BIO_new(PluginHelpers::LibCryptoPkey.bio_s_mem)
      return "" if bio.null?
      begin
        PluginHelpers::LibCryptoPkey.err_print_errors(bio)
        ptr = Pointer(UInt8).null
        len = LibCrypto.BIO_ctrl(bio, BIO_CTRL_INFO, 0, pointerof(ptr))
        len > 0 && !ptr.null? ? String.new(ptr, len) : ""
      ensure
        LibCrypto.BIO_free(bio)
      end
    end

    # The success shape AnsibleModule's exit_json sends from dump(): no msg,
    # and dhparams only when return_content asked for it (null when the file
    # does not exist, which is what state=absent's real run reports after
    # the delete).
    private def success_result(changed : Bool, path : String, size : Int32, backup_file : String? = nil) : PluginResult
      res = PluginResult.new(changed: changed, failed: false, key_order: SUCCESS_KEY_ORDER, size: size, filename: path)
      res.extra["backup_file"] = JSON::Any.new(backup_file) if backup_file
      if true?(@params["return_content"]?)
        content = File.exists?(path) ? File.read(path) : nil
        res.extra["dhparams"] = content.nil? ? JSON::Any.new(nil) : JSON::Any.new(content)
      end
      res
    end

    # community.crypto's write_file + AnsibleModule#atomic_move: the temp is
    # created 0600, then a REPLACED destination keeps its own mode/owner
    # (atomic_move's keep_dest_attrs copystat), while a NEW destination is
    # chmodded to 0666 & ~umask. krikri used to leave every generated file
    # at the 0600 temp mode, diverging on both shapes.
    private def write_generated(path : String, pem : String) : Nil
      tmp = File.tempname("dhparam", dir: File.dirname(path))
      File.write(tmp, pem, perm: 0o600)
      begin
        if File.exists?(path)
          info = File.info(path)
          File.chmod(tmp, info.permissions.value)
          begin
            File.chown(tmp, uid: info.owner_id.to_i, gid: info.group_id.to_i)
          rescue File::Error
            # atomic_move swallows EPERM from the copystat chown too.
          end
        else
          File.chmod(tmp, 0o666 & ~creation_umask)
        end
        File.rename(tmp, path)
      ensure
        File.delete(tmp) if File.exists?(tmp)
      end
    end

    private def apply_attrs(path : String) : Bool
      before = File.info(path).permissions.value
      apply_owner_group_mode(path, file_attr_param("owner"), file_attr_param("group"), file_attr_param("mode"))
      File.info(path).permissions.value != before
    rescue File::Error
      false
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

plugin = Krikri::OpensslDhparamPlugin.new(config)
plugin.run
