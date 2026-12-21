#!/usr/bin/env crystal

require "json"
require "file_utils"
require "../src/krikri/base_plugin"
require "../src/krikri/plugin_helpers/ansible_arg_validation"
require "../src/krikri/plugin_helpers/file_attrs"
require "../src/krikri/plugin_helpers/python_lib_gate"
require "../src/krikri/plugin_helpers/text_file_io"

module Krikri
  # community.general.htpasswd, ported from the 12.5.0 module on top of
  # passlib's own HtpasswdFile semantics: main's blank-line rewrite, the
  # preserved comment/duplicate source layout, passlib's hashing and
  # verification errors, and check_file_attrs' message append.
  class HtpasswdPlugin < BasePlugin
    include PluginHelpers::FileAttrs
    include PluginHelpers::AnsibleArgValidation

    SPEC = {
      "path"          => ["dest", "destfile"],
      "name"          => ["username"],
      "password"      => [] of String,
      "hash_scheme"   => ["crypt_scheme"],
      "state"         => [] of String,
      "create"        => [] of String,
      "mode"          => [] of String,
      "owner"         => [] of String,
      "group"         => [] of String,
      "seuser"        => [] of String,
      "serole"        => [] of String,
      "selevel"       => [] of String,
      "setype"        => [] of String,
      "attributes"    => ["attr"],
      "unsafe_writes" => [] of String,
    }

    protected def bool_params : Array(String)
      %w[create unsafe_writes]
    end

    @alias_warnings = [] of String

    def initialize(config : JSON::Any)
      super(config)
      @alias_warnings = SPEC.flat_map do |canonical, aliases|
        next [] of String unless @params.has_key?(canonical)
        aliases.select { |name| @params.has_key?(name) }.map do |name|
          "Both option #{canonical} and its alias #{name} are set."
        end
      end
      resolve_param_aliases!(SPEC)
    end

    def finalize_result(result : PluginResult) : PluginResult
      result = super
      unless @alias_warnings.empty? || ModuleCrashWording.crash_msg?(result.msg)
        existing = result.extra["warnings"]?.try(&.as_a?) || [] of JSON::Any
        result.extra["warnings"] = JSON::Any.new(
          @alias_warnings.map { |text| JSON::Any.new(text) } + existing.to_a)
      end
      mask_no_log!(result)
      result
    end

    def execute : PluginResult # ameba:disable Metrics/CyclomaticComplexity
      if err = validate_arguments
        return err
      end

      if gate = passlib_gate
        return PluginResult.new(changed: false, failed: true, msg: gate[:msg])
      end

      raw_path = @params["path"]? || ""
      path = expand_tilde(expand_dollar_vars(raw_path))
      name = @params["name"]? || ""
      scheme = @params["hash_scheme"]? || "apr_md5_crypt"
      state = @params["state"]? || "present"
      check_mode = true?(@params["_ansible_check_mode"]?)
      create = @params["create"]?.nil? ? true : true?(@params["create"]?)
      password = explicit_null_param?("password") ? nil : @params["password"]?

      # main()'s blank-line pre-pass runs before present/absent and
      # before any passlib scheme validation.
      override = preprocess_blank_lines(path, check_mode)
      return override if override.is_a?(PluginResult)
      effective_content = override

      exists = effective_content ? true : File.exists?(path)

      msg, content_changed = if state == "absent"
                               outcome = run_absent(path, name, effective_content, exists, check_mode)
                               return outcome if outcome.is_a?(PluginResult)
                               outcome
                             else
                               outcome = run_present(path, name, password, scheme, create, check_mode,
                                 effective_content, exists)
                               return outcome if outcome.is_a?(PluginResult)
                               outcome
                             end

      attrs_changed, failure = run_check_file_attrs(path, check_mode)
      return failure if failure

      finish(msg, content_changed, attrs_changed)
    end

    private def validate_arguments : PluginResult?
      missing = [] of String
      missing << "path" unless @params.has_key?("path")
      missing << "name" unless @params.has_key?("name")
      return missing_required_error(missing) unless missing.empty?

      validate_bool_params!

      state = @params["state"]? || "present"
      unless %w[present absent].includes?(state)
        return choices_error("state", %w[present absent], state)
      end

      if unsupported = unsupported_param_keys(@params, SPEC)
        unless unsupported.empty?
          return unsupported_params_error("community.general.htpasswd", unsupported, SPEC)
        end
      end

      nil
    end

    private def passlib_python : String?
      Krikri.interpreter_from_vars(@vars) || Krikri.discovered_target_python
    end

    private def passlib_gate : {msg: String, detail: String}?
      Krikri.missing_python_library("passlib", "passlib.apache", passlib_python)
    end

    # Reads the file the way main()'s first try block does: text mode
    # UTF-8 (an undecodable file crashes the module outside the final
    # try), OSError swallowed, blank lines removed (in-place, or into a
    # temp copy under check mode). Returns the content operations should
    # parse when it differs from disk.
    private def preprocess_blank_lines(path : String, check_mode : Bool) : String? | PluginResult
      return nil unless File.exists?(path) && !File.directory?(path)

      bytes = begin
        File.read(path).to_slice
      rescue File::Error
        return nil
      end
      decoded, decode_err = PluginHelpers::TextFileIO.decode(bytes, "utf-8")
      return PluginResult.module_crash(decode_err) if decode_err

      normalized = decoded.gsub("\r\n", "\n").gsub("\r", "\n")
      lines = split_keepends(normalized)
      return nil unless lines.any? { |line| line.strip.empty? }

      stripped = lines.reject { |line| line.strip.empty? }.join
      if check_mode
        return stripped
      end

      begin
        File.write(path, stripped)
        stripped
      rescue File::Error
        String.new(bytes)
      end
    end

    private def split_keepends(text : String) : Array(String)
      lines = [] of String
      start = 0
      bytesize = text.bytesize
      while start < bytesize
        if idx = text.byte_index('\n'.ord, start)
          lines << text.byte_slice(start, idx - start + 1)
          start = idx + 1
        else
          lines << text.byte_slice(start, bytesize - start)
          break
        end
      end
      lines
    end

    private def run_present(path : String, name : String, password : String?, scheme : String,
                            create : Bool, check_mode : Bool, effective_content : String?,
                            exists : Bool) : {String, Bool} | PluginResult
      # present() builds the CryptContext before looking at the path.
      _, err = passlib_call({"op" => JSON::Any.new("context"), "scheme" => JSON::Any.new(scheme)})
      return failed_result(err) if err

      return run_present_missing(path, name, password, scheme, create, check_mode) unless exists
      run_present_existing(path, name, password, scheme, check_mode, effective_content)
    end

    private def run_present_existing(path : String, name : String, password : String?, scheme : String,
                                     check_mode : Bool, effective_content : String?) : {String, Bool} | PluginResult
      # HtpasswdFile(dest, new=False, default_scheme=..., context=...)
      # copies the context's default before it loads the file.
      _, prep_err = passlib_call({"op" => JSON::Any.new("prepare"), "scheme" => JSON::Any.new(scheme)})
      return failed_result(prep_err) if prep_err

      source, load_err = load_source(path, effective_content)
      return failed_result(load_err) if load_err

      existing_hash = source.records[name]?
      password_json = password.nil? ? JSON::Any.new(nil) : JSON::Any.new(password)
      hash_json = existing_hash.nil? ? JSON::Any.new(nil) : JSON::Any.new(existing_hash)
      check, check_err = passlib_call({
        "op"            => JSON::Any.new("check"),
        "scheme"        => JSON::Any.new(scheme),
        "username"      => JSON::Any.new(name),
        "password"      => password_json,
        "existing_hash" => hash_json,
      })
      return failed_result(check_err) if check_err
      found = check.try(&.["found"]?).try(&.as_bool?) || false
      return {"#{name} already present", false} if found
      return {"Add/update #{name}", true} if check_mode

      hash, hash_err = passlib_hash(scheme, name, password)
      return failed_result(hash_err) if hash_err
      source.set(name, hash)
      if write_failure = write_file(path, source.render)
        return write_failure
      end
      {"Add/update #{name}", true}
    end

    private def run_present_missing(path : String, name : String, password : String?, scheme : String,
                                    create : Bool, check_mode : Bool) : {String, Bool} | PluginResult
      return failed_result("Destination #{path} does not exist") unless create
      return {"Create #{path}", true} if check_mode

      if dir_failure = create_missing_directories(path)
        return dir_failure
      end
      hash, hash_err = passlib_hash(scheme, name, password)
      return failed_result(hash_err) if hash_err
      if write_failure = write_file(path, "#{name}:#{hash}\n")
        return write_failure
      end
      {"Created #{path} and added #{name}", true}
    end

    private def run_absent(path : String, name : String, effective_content : String?,
                           exists : Bool, check_mode : Bool) : {String, Bool} | PluginResult
      unless exists
        result = PluginResult.new(changed: false, failed: false,
          msg: "#{name} not present", key_order: %w[msg changed])
        result.extra["warnings"] = JSON::Any.new([JSON::Any.new("#{path} does not exist")])
        return result
      end

      source, load_err = load_source(path, effective_content)
      return failed_result(load_err) if load_err

      unless source.has_user?(name)
        return {"#{name} not present", false}
      end

      unless check_mode
        source.delete(name)
        if write_failure = write_file(path, source.render)
          return write_failure
        end
      end
      {"Remove #{name}", true}
    end

    private def passlib_hash(scheme : String, username : String, password : String?) : {String, String?}
      password_json = password.nil? ? JSON::Any.new(nil) : JSON::Any.new(password)
      response, err = passlib_call({
        "op"       => JSON::Any.new("hash"),
        "scheme"   => JSON::Any.new(scheme),
        "username" => JSON::Any.new(username),
        "password" => password_json,
      })
      return {"", err} if err
      hash = response.try(&.["hash"]?).try(&.as_s?)
      {hash || "", hash.nil? ? "passlib returned no hash" : nil}
    end

    private def passlib_call(request : Hash(String, JSON::Any)) : {JSON::Any?, String?}
      python = passlib_python || "python3"
      stdout = IO::Memory.new
      stderr = IO::Memory.new
      begin
        Process.run(python, ["-c", PASSLIB_HELPER], input: IO::Memory.new(request.to_json),
          output: stdout, error: stderr)
      rescue ex
        return {nil, ex.message || "Failed to run Python"}
      end

      parsed = begin
        JSON.parse(stdout.to_s)
      rescue JSON::ParseException
        nil
      end
      unless parsed
        detail = stderr.to_s.strip
        return {nil, detail.empty? ? "passlib helper failed" : detail}
      end
      if error = parsed["error"]?
        return {nil, error.as_s}
      end
      {parsed, nil}
    end

    private def load_source(path : String, effective_content : String?) : {HtSource, String?}
      content = if effective = effective_content
                  effective
                else
                  begin
                    String.new(File.read(path).to_slice)
                  rescue ex : File::Error
                    return {HtSource.new, python_os_error(ex, path)}
                  rescue ex : IO::Error
                    return {HtSource.new, "[Errno 21] Is a directory: '#{path}'"} if File.directory?(path)
                    return {HtSource.new, ex.message || "OSError"}
                  end
                end
      parse_source(content)
    end

    private def parse_source(content : String) : {HtSource, String?}
      source = HtSource.new
      skipped = String::Builder.new
      lines = split_keepends(content)
      lines.each_with_index do |line, index|
        tmp = ascii_lstrip(line)
        if tmp.empty? || tmp.starts_with?('#')
          skipped << line
          next
        end

        record = ascii_rstrip(line)
        parts = record.split(':', remove_empty: false)
        unless parts.size == 2
          return {HtSource.new, "malformed htpasswd file (error reading line #{index + 1})"}
        end
        key = parts[0]
        value = parts[1]
        if source.records.has_key?(key)
          skipped << line
          next
        end
        unless skipped.empty?
          source.entries << SourceEntry.new(SourceKind::Skipped, skipped.to_s)
          skipped = String::Builder.new
        end
        source.records[key] = value
        source.entries << SourceEntry.new(SourceKind::Record, key)
      end
      trailing = skipped.to_s
      source.entries << SourceEntry.new(SourceKind::Skipped, trailing) unless ascii_rstrip(trailing).empty?
      {source, nil}
    end

    # Python bytes.lstrip/rstrip: ASCII whitespace only, preserving any
    # leading whitespace on a username line and all raw skipped lines.
    private def ascii_lstrip(line : String) : String
      index = 0
      bytes = line.to_slice
      while index < bytes.size && ascii_whitespace?(bytes[index])
        index += 1
      end
      String.new(bytes[index, bytes.size - index])
    end

    private def ascii_rstrip(line : String) : String
      stop = line.bytesize
      bytes = line.to_slice
      while stop > 0 && ascii_whitespace?(bytes[stop - 1])
        stop -= 1
      end
      String.new(bytes[0, stop])
    end

    private def ascii_whitespace?(byte : UInt8) : Bool
      byte == 0x20_u8 || byte == 0x09_u8 || byte == 0x0a_u8 || byte == 0x0d_u8 || byte == 0x0b_u8 || byte == 0x0c_u8
    end

    private def create_missing_directories(path : String) : PluginResult?
      dir = python_dirname(path)
      if dir.empty?
        return failed_result("[Errno 2] No such file or directory: ''")
      end
      return nil if Dir.exists?(dir)
      begin
        FileUtils.mkdir_p(dir)
      rescue ex : File::Error
        return failed_result(os_error_text(ex, first_missing_component(dir) || dir))
      end
      nil
    end

    private def first_missing_component(dir : String) : String?
      parts = dir.split('/').reject(&.empty?)
      return nil if parts.empty?
      cursor = dir.starts_with?('/') ? "/" : ""
      parts.each do |part|
        cursor = cursor.empty? || cursor.ends_with?('/') ? cursor + part : "#{cursor}/#{part}"
        return cursor unless File.exists?(cursor) || Dir.exists?(cursor)
      end
      nil
    end

    private def python_dirname(path : String) : String
      idx = path.rindex('/')
      return "" unless idx
      return "/" if idx == 0
      path[0...idx]
    end

    private def os_error_text(e : File::Error, dir : String) : String
      errno = e.os_error.try(&.value)
      case errno
      when  1 then "[Errno 1] Operation not permitted: '#{dir}'"
      when  2 then "[Errno 2] No such file or directory: '#{dir}'"
      when 13 then "[Errno 13] Permission denied: '#{dir}'"
      when 17 then "[Errno 17] File exists: '#{dir}'"
      when 20 then "[Errno 20] Not a directory: '#{dir}'"
      else         "[Errno #{errno}] #{e.message}"
      end
    end

    private def python_os_error(ex : File::Error, path : String) : String
      if err = ex.os_error
        "[Errno #{err.value}] #{err.message}: '#{path}'"
      else
        ex.message || "OSError"
      end
    end

    private def write_file(path : String, content : String) : PluginResult?
      # open(path, "wb") creates 0666 & ~umask; Crystal's File.write
      # defaults to 0644, which broke the mode check_file_attrs reports.
      File.open(path, "w", 0o666) { |file| file.print(content) }
      nil
    rescue ex : File::Error
      failed_result(python_os_error(ex, path))
    end

    private def run_check_file_attrs(path : String, check_mode : Bool) : {Bool, PluginResult?}
      if check_mode && !File.exists?(path)
        # basic.py's check_file_absent_if_check_mode short-circuits each
        # requested setter to "changed" before any lookup or chattr.
        return {fs_attr_requested?, nil}
      end
      apply_file_attrs(path, check_mode, report_in_check_mode: true)
    end

    private def fs_attr_requested? : Bool
      %w[owner group mode attributes].any? { |key| !file_attr_param(key).nil? }
    end

    private def finish(msg : String, content_changed : Bool, attrs_changed : Bool) : PluginResult
      changed = content_changed
      if attrs_changed
        msg += " and " if changed
        changed = true
        msg += "ownership, perms or SE linux context changed"
      end

      PluginResult.new(
        changed: changed,
        failed: false,
        msg: msg,
        key_order: %w[msg changed]
      )
    end

    private def failed_result(msg : String) : PluginResult
      PluginResult.new(changed: false, failed: true, msg: msg)
    end

    # AnsibleModule fail_json's remove_values censors every provided
    # no_log option value (password) from every string in the result.
    private def mask_no_log!(result : PluginResult) : Nil
      return if explicit_null_param?("password")
      secret = @params["password"]?
      return if secret.nil? || secret.empty?

      if result.msg == secret
        result.msg = "VALUE_SPECIFIED_IN_NO_LOG_PARAMETER"
      else
        result.msg = result.msg.gsub(secret, "********")
      end
      extra = result.extra.dup
      result.extra.clear
      extra.each do |key, value|
        result.extra[key] = mask_json(value, secret)
      end
    end

    private def mask_string(text : String, secret : String) : String
      return "VALUE_SPECIFIED_IN_NO_LOG_PARAMETER" if text == secret
      text.gsub(secret, "********")
    end

    private def mask_json(value : JSON::Any, secret : String) : JSON::Any
      case raw = value.raw
      when String
        JSON::Any.new(mask_string(raw, secret))
      when Array
        JSON::Any.new(raw.map { |item| mask_json(item, secret) })
      when Hash
        JSON::Any.new(raw.to_h { |key, item| {key, mask_json(item, secret)} })
      else
        value
      end
    end

    private class HtSource
      getter records : Hash(String, String)
      getter entries : Array(SourceEntry)

      def initialize
        @records = Hash(String, String).new
        @entries = [] of SourceEntry
      end

      def has_user?(name : String) : Bool
        @records.has_key?(name)
      end

      def set(name : String, hash : String) : Nil
        unless @records.has_key?(name)
          @entries << SourceEntry.new(SourceKind::Record, name)
        end
        @records[name] = hash
      end

      def delete(name : String) : Nil
        @records.delete(name)
      end

      def render : String
        String.build do |io|
          @entries.each do |entry|
            case entry.kind
            when SourceKind::Record
              if hash = @records[entry.text]?
                io << entry.text << ':' << hash << '\n'
              end
            when SourceKind::Skipped
              io << entry.text
            end
          end
        end
      end
    end

    private enum SourceKind
      Record
      Skipped
    end

    private record SourceEntry, kind : SourceKind, text : String

    PASSLIB_HELPER = <<-PY
      import json, sys, warnings
      warnings.filterwarnings("ignore")

      def main():
          try:
              from passlib.apache import HtpasswdFile, htpasswd_context
              from passlib.context import CryptContext
              apache_hashes = ["apr_md5_crypt", "des_crypt", "ldap_sha1", "plaintext"]
              req = json.load(sys.stdin)
              op = req["op"]
              scheme = req.get("scheme")
              if op in ("context", "prepare", "check", "hash"):
                  if scheme in apache_hashes:
                      context = htpasswd_context
                  else:
                      context = CryptContext(schemes=[scheme] + apache_hashes)
                  if op == "context":
                      print(json.dumps({"ok": True}))
                      return
                  ht = HtpasswdFile(new=True, default_scheme=scheme, context=context)
                  if op == "prepare":
                      print(json.dumps({"ok": True}))
                      return
                  username = req.get("username")
                  if op == "check":
                      ht._encode_user(username)
                      existing_hash = req.get("existing_hash")
                      if existing_hash is None:
                          print(json.dumps({"found": False}))
                          return
                      password = req.get("password")
                      secret = password.encode("utf-8") if isinstance(password, str) else password
                      ok, new_hash = ht.context.verify_and_update(secret, existing_hash.encode("utf-8"))
                      print(json.dumps({"found": bool(ok)}))
                      return
                  if op == "hash":
                      password = req.get("password")
                      ht.set_password(username, password)
                      value = ht.get_hash(username)
                      if isinstance(value, bytes):
                          value = value.decode("utf-8")
                      print(json.dumps({"hash": value}))
                      return
              print(json.dumps({"error": "unknown op"}))
          except Exception as e:
              print(json.dumps({"error": str(e)}))

      main()
      PY
  end
end

input = STDIN.gets_to_end
config = JSON.parse(input)
plugin = Krikri::HtpasswdPlugin.new(config)
plugin.run
