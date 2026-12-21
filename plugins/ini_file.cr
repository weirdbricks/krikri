#!/usr/bin/env crystal

require "json"
require "file_utils"
require "random/secure"
require "../src/krikri/base_plugin"
require "../src/krikri/plugin_helpers/file_attrs"
require "../src/krikri/plugin_helpers/text_file_io"

module Krikri
  # ini_file plugin - manages [section]/option=value entries in an INI-style
  # config file, ported from community.general 12.5.0's ini_file.py
  # (do_ini/match_opt/match_active_opt) so the line mutations, per-branch
  # msg strings, diff dict and result fields match byte for byte.
  class IniFilePlugin < BasePlugin
    include PluginHelpers::FileAttrs

    # Real's match_opt/match_active_opt call re.escape(option) on the raw
    # module param; when option is Python None (task omitted or null option)
    # re.escape raises this TypeError, which AnsibleModule's top-level handler
    # turns into a failed module-crash result. Raised from the same match
    # sites so the exclusive path crashes identically.
    class OptionNoneMatchCrash < Exception; end

    private struct OptionMatch
      getter value : String
      getter comment : String

      def initialize(@value : String, @comment : String)
      end
    end

    private struct SectionCondition
      getter option : String
      getter values : Array(String)

      def initialize(@option : String, @values : Array(String))
      end
    end

    private struct DoIniOutcome
      getter? changed : Bool
      getter msg : String
      getter before : String
      getter content : String
      getter target_filename : String

      def initialize(@changed : Bool, @msg : String, @before : String, @content : String, @target_filename : String)
      end
    end

    @alias_warning : String? = nil

    def execute : PluginResult
      if @params.has_key?("path") && @params.has_key?("dest")
        @alias_warning = "Both option path and its alias dest are set."
      end
      attach_alias_warning(execute_inner)
    end

    private def execute_inner : PluginResult # ameba:disable Metrics/CyclomaticComplexity
      resolve_param_aliases!({"path" => ["dest"]})

      path = param_given?("path") ? @params["path"]? : nil
      return missing_param("path") unless path
      path = expand_tilde(path)

      section = param_given?("section") ? @params["section"]? : nil
      option = param_given?("option") ? @params["option"]? : nil
      value = param_given?("value") ? @params["value"]? : nil
      values_param = param_given?("values") ? @params["values"]? : nil

      state = param_given?("state") ? (@params["state"]? || "present") : "present"
      create = true?(@params["create"]?, true)
      exclusive = true?(@params["exclusive"]?, true)
      no_extra_spaces = true?(@params["no_extra_spaces"]?, false)
      ignore_spaces = true?(@params["ignore_spaces"]?, false)
      allow_no_value = true?(@params["allow_no_value"]?, false)
      modify_inactive_option = true?(@params["modify_inactive_option"]?, true)
      backup = true?(@params["backup"]?, false)
      follow = true?(@params["follow"]?, false)
      check_mode = true?(@params["_ansible_check_mode"]?)

      initial = initial_values(value, values_param)
      return initial if initial.is_a?(PluginResult)
      input_values = initial

      if state == "present" && !allow_no_value && value.nil? && (values_param.nil? || input_values.empty?)
        return PluginResult.new(changed: false, failed: true,
          msg: "Parameter 'value(s)' must be defined if state=present and allow_no_value=False.")
      end

      section_conditions = parse_section_has_values

      outcome = begin
        do_ini(path, section, section_conditions, option, input_values, state, exclusive,
          no_extra_spaces, ignore_spaces, create, allow_no_value, modify_inactive_option,
          follow, check_mode)
      rescue ex : OptionNoneMatchCrash
        return PluginResult.module_crash(ex.message || "decoding to str: need a bytes-like object, NoneType found")
      end
      return outcome if outcome.is_a?(PluginResult)

      backup_file : String? = nil
      if outcome.changed? && !check_mode && backup
        backup_file = backup_local(outcome.target_filename)
      end

      write_atomic(outcome.target_filename, outcome.content) if outcome.changed? && !check_mode

      diff = if @diff_mode
               generate_unified_diff(outcome.before, outcome.content, "#{path} (content)", "#{path} (content)")
             else
               generate_unified_diff("", "", "#{path} (content)", "#{path} (content)")
             end

      changed = outcome.changed?
      # Real main()'s tail, AFTER do_ini returns:
      # `if not module.check_mode and os.path.exists(path):
      #    changed = module.set_fs_attributes_if_different(file_args, changed)`.
      # It runs on an UNCHANGED content result too, so a mode:/owner:/group:
      # that drifted from the file is itself a change.
      if !check_mode && File.exists?(path)
        attrs_changed, failure = apply_file_attrs(path, check_mode)
        return failure if failure
        changed = changed || attrs_changed
      end

      result = PluginResult.new(
        changed: changed,
        failed: false,
        msg: outcome.msg,
        diff: diff,
        path: path,
        key_order: SUCCESS_KEY_ORDER
      )
      # Real passes backup_local's return straight through: an existing file's
      # backup is its path, a missing created file's is the empty string (the
      # key is still present because main only skips None).
      if bf = backup_file
        result.extra["backup_file"] = JSON::Any.new(bf)
      end
      add_path_info(result, path)
      result
    end

    # Ansible.builtin.ini_file's registered-result key order (live-verified
    # via `{{ r | to_json }}` on registered ini_file: tasks): changed, diff,
    # msg, path, then backup_file only when one was taken, then the
    # add_path_info stat block and failed.
    private SUCCESS_KEY_ORDER = %w[changed diff msg path backup_file uid gid owner group mode state secontext size failed]

    # main()'s value/values merge (value=v is values=[v]) and its argument
    # mutual-exclusion check: Ansible counts KEY PRESENCE, so both keys given
    # is rejected even when one is null.
    private def initial_values(value : String?, values_param : String?) : Array(String) | PluginResult
      if @params.has_key?("value") && @params.has_key?("values")
        return PluginResult.new(changed: false, failed: true, msg: "parameters are mutually exclusive: value|values")
      end

      if !value.nil?
        [value]
      elsif values_param.nil?
        [] of String
      else
        parse_values_list(values_param)
      end
    end

    # `values` arrives as the JSON-stringified list form from the playbook
    # parser (list-valued module params are comma-joined otherwise, which
    # fuses commas and erases an empty-string member). A plain string gets
    # Ansible's type=list comma split; a bare scalar is one element.
    private def parse_values_list(raw : String) : Array(String)
      if native = non_string_param("values")
        case value = native.raw
        when String
          return value.split(",")
        when Array
          return value.map { |item| item.as_s? || scalar_text(item) }
        when Nil
          return [] of String
        else
          return [scalar_text(native)]
        end
      end
      parsed = JSON.parse(raw) rescue nil
      if parsed
        if arr = parsed.as_a?
          return arr.map { |item| item.as_s? || scalar_text(item) }
        end
        return parsed.as_s.split(",") if parsed.as_s?
      end
      raw.split(",")
    rescue
      raw.split(",")
    end

    # section_has_values is a JSON array on the wire (the parser's container
    # marker is stripped to compact JSON). Real main normalizes each condition
    # so value=v becomes values=[v] and a missing/null values becomes [].
    private def parse_section_has_values : Array(SectionCondition)
      raw = @params["section_has_values"]?
      return [] of SectionCondition if raw.nil? || raw.empty?

      parsed = JSON.parse(raw) rescue nil
      list = parsed.try(&.as_a?)
      return [] of SectionCondition unless list

      list.compact_map do |entry|
        raw_entry = entry.raw
        obj = if raw_entry.is_a?(Hash)
                entry.as_h?
              elsif raw_entry.is_a?(String)
                parse_condition_string(raw_entry)
              end
        next unless obj
        condition_from_hash(obj)
      end
    end

    private def condition_from_hash(obj : Hash(String, JSON::Any)) : SectionCondition?
      opt_text = obj["option"]?.try(&.as_s?)
      return nil unless opt_text

      vals = [] of String
      if value_raw = obj["value"]?
        if !value_raw.raw.nil?
          vals << scalar_text(value_raw)
        elsif values_raw = obj["values"]?
          append_scalar_values(vals, values_raw)
        end
      elsif values_raw = obj["values"]?
        append_scalar_values(vals, values_raw)
      end
      SectionCondition.new(opt_text, vals)
    end

    # Ansible's check_type_dict accepts a JSON/dict-shaped string or
    # key=value fields separated by commas/spaces for a list element.
    private def parse_condition_string(text : String) : Hash(String, JSON::Any)?
      trimmed = text.strip
      if trimmed.starts_with?("{")
        parsed = JSON.parse(trimmed) rescue nil
        if hash = parsed.try(&.as_h?)
          return hash
        end
      end
      return nil unless trimmed.includes?("=")
      fields = split_dict_fields(trimmed)
      return nil if fields.empty?
      hash = Hash(String, JSON::Any).new
      fields.each do |field|
        key, sep, val = field.partition("=")
        return nil unless sep == "="
        hash[key] = JSON::Any.new(val)
      end
      hash
    end

    private def split_dict_fields(text : String) : Array(String)
      fields = [] of String
      buffer = String::Builder.new
      in_quote : Char? = nil
      in_escape = false
      text.strip.each_char do |char|
        if in_escape
          buffer << char
          in_escape = false
        elsif char == '\\'
          in_escape = true
        elsif in_quote.nil? && (char == '\'' || char == '"')
          in_quote = char
        elsif in_quote == char
          in_quote = nil
        elsif in_quote.nil? && (char == ',' || char == ' ')
          field = buffer.to_s
          fields << field unless field.empty?
          buffer = String::Builder.new
        else
          buffer << char
        end
      end
      field = buffer.to_s
      fields << field unless field.empty?
      fields
    end

    private def append_scalar_values(vals : Array(String), raw : JSON::Any) : Nil
      if arr = raw.as_a?
        arr.each { |item| vals << scalar_text(item) }
      elsif !raw.raw.nil?
        vals << scalar_text(raw)
      end
    end

    private def scalar_text(raw : JSON::Any) : String
      case value = raw.raw
      when String then value
      when Bool   then value ? "True" : "False"
      when Nil    then ""
      else             value.to_s
      end
    end

    # Real do_ini's algorithm over lines WITHOUT their trailing newline (all
    # lines are normalized to have one before the logic runs, exactly like
    # Python's text-mode reading). Returns a failure PluginResult for
    # create=false against a missing destination, or the outcome.
    private def do_ini(path : String, section : String?, section_conditions : Array(SectionCondition), # ameba:disable Metrics/CyclomaticComplexity
                       option : String?, input_values : Array(String), state : String,
                       exclusive : Bool, no_extra_spaces : Bool, ignore_spaces : Bool,
                       create : Bool, allow_no_value : Bool, modify_inactive_option : Bool,
                       follow : Bool, check_mode : Bool) : DoIniOutcome | PluginResult
      values = dedupe_values(input_values)

      target_filename = follow && File.symlink?(path) ? resolve_realpath(path) : path
      lines = [] of String
      before = ""
      no_final_newline = false

      if !File.exists?(target_filename)
        unless create
          failure = PluginResult.new(changed: false, failed: true,
            msg: "Destination #{target_filename} does not exist!")
          failure.extra["rc"] = JSON::Any.new(257_i64)
          return failure
        end
        destpath = File.dirname(target_filename)
        if !Dir.exists?(destpath) && !check_mode
          begin
            Dir.mkdir_p(destpath)
          rescue ex : File::Error
            return PluginResult.module_crash(ex.message || "")
          end
        end
      else
        read_result = read_ini_text(target_filename)
        return read_result if read_result.is_a?(PluginResult)
        before = read_result
        lines = split_python_lines(before)
        no_final_newline = !before.empty? && !before.ends_with?("\n")
      end

      changed = false
      lines << "" if lines.empty?
      changed = true if no_final_newline

      fake_section = "ad01e11446efb704fcdbdb21f2c43757423d91c5"
      lines.insert(0, "[#{fake_section}]")
      lines << "["
      section_name = (section.nil? || section.empty?) ? fake_section : section
      within_section = false
      section_start = 0
      section_end = 0
      msg = "OK"
      option_no_value_present = false

      section_pattern = Regex.new("\\A\\[\\s*#{Regex.escape(section_name.strip)}\\s*\\]")
      lines.each_with_index do |line, index|
        if within_section && line.starts_with?("[")
          if check_section_has_values(section_conditions, lines[section_start...index])
            section_end = index
            break
          else
            within_section = false
            section_start = 0
            section_end = 0
          end
        end
        if section_pattern.matches?(line)
          within_section = true
          section_start = index
        end
      end

      before_lines = lines[0...section_start]
      section_lines = lines[section_start...section_end]
      after_lines = lines[section_end...lines.size]
      changed_lines = Array(Int32).new(section_lines.size, 0)

      if state == "present"
        if opt = option
          unless opt.empty?
            changed, msg, option_no_value_present = present_option_pass(changed, msg, section_lines, changed_lines,
              opt, values, allow_no_value, no_extra_spaces, ignore_spaces,
              modify_inactive_option)
          end
        end
      end

      if state == "present" && exclusive && !allow_no_value
        changed, msg = exclusive_passes(changed, msg, section_lines, changed_lines,
          option, values, no_extra_spaces, ignore_spaces, modify_inactive_option)
      end

      if state == "present"
        changed, msg = insert_missing_lines(changed, msg, section_lines, option, values,
          allow_no_value, no_extra_spaces, option_no_value_present)
      end

      if state == "absent"
        changed, msg, section_lines = absent_pass(changed, msg, section_lines, option, values, exclusive)
      end

      lines = before_lines + section_lines + after_lines
      lines.delete_at(0) unless lines.empty?
      lines.pop unless lines.empty?

      if !within_section && state == "present"
        lines << "[#{section_name}]"
        msg = "section and option added"
        section_conditions.each do |cond|
          if opt = option
            if cond.option != opt
              append_condition_lines(lines, cond, no_extra_spaces, allow_no_value)
            elsif !exclusive
              cond.values.each { |val| values << val unless values.includes?(val) }
            end
          else
            append_condition_lines(lines, cond, no_extra_spaces, allow_no_value)
          end
        end
        if opt = option
          if !opt.empty? && !values.empty?
            values.each { |val| lines << format_option(opt, val, no_extra_spaces) }
          elsif !opt.empty? && values.empty? && allow_no_value
            lines << opt
          else
            msg = "only section added"
          end
        else
          msg = "only section added"
        end
        changed = true
      end

      content = lines.empty? ? "" : lines.map { |line| "#{line}\n" }.join
      DoIniOutcome.new(changed, msg, before, content, target_filename)
    end

    private def append_condition_lines(lines : Array(String), cond : SectionCondition,
                                       no_extra_spaces : Bool, allow_no_value : Bool) : Nil
      if !cond.values.empty?
        cond.values.each { |val| lines << format_option(cond.option, val, no_extra_spaces) }
      elsif allow_no_value
        lines << cond.option
      end
    end

    # Python os.path.realpath resolves a dangling symlink lexically (the
    # target path need not exist), while Crystal File.realpath stats through
    # the link and raises for a missing target. follow=true on a dangling
    # symlink must create the target file and leave the link itself alone.
    private def resolve_realpath(path : String) : String
      begin
        return File.realpath(path)
      rescue File::Error
      end
      current = File.expand_path(path)
      40.times do
        break unless File.symlink?(current)
        link = File.readlink(current)
        current = File.expand_path(link, File.dirname(current))
      end
      current
    end

    # Reads the file the way Python's io.open(..., encoding="utf-8-sig") does:
    # discard a leading UTF-8 BOM and translate \r\n / \r to \n (universal
    # newlines). Both are observable: real rewrites CRLF files as LF on any
    # change and never preserves the BOM.
    private def read_ini_text(path : String) : String | PluginResult
      raw = begin
        File.read(path)
      rescue ex : IO::Error
        return PluginResult.module_crash(python_open_error(path, ex))
      end
      bytes = raw.to_slice
      # Python's utf-8-sig strips the 3-byte BOM before decoding, so decode
      # error positions are relative to the post-BOM bytes too.
      if bytes.size >= 3 && bytes[0] == 0xEF_u8 && bytes[1] == 0xBB_u8 && bytes[2] == 0xBF_u8
        bytes = bytes[3..]
      end
      decoded, failure = PluginHelpers::TextFileIO.decode(bytes, "utf-8")
      if failure
        return PluginResult.module_crash(failure)
      end
      decoded = decoded.gsub("\r\n", "\n")
      decoded.gsub("\r", "\n")
    end

    # Python's str(OSError) for open(path) failures, which AnsibleModule's
    # crash wrapper surfaces verbatim (e.g. a directory path raises
    # IsADirectoryError: "[Errno 21] Is a directory: '<path>'").
    private def python_open_error(path : String, ex : IO::Error) : String
      if errno = ex.os_error
        strerror = errno.try(&.message) || "Unknown error"
        return "[Errno #{errno.value}] #{strerror}: '#{path}'"
      end
      ex.message || "OSError"
    end

    # Python readlines() on a file whose lines are already newline-normalized:
    # split on \n and drop the empty tail a final newline produces.
    private def split_python_lines(text : String) : Array(String)
      return [] of String if text.empty?
      parts = text.split('\n')
      parts.pop if parts.last?.try(&.empty?)
      parts
    end

    private def dedupe_values(values : Array(String)) : Array(String)
      unique = [] of String
      values.each { |value| unique << value unless unique.includes?(value) }
      unique
    end

    private def check_section_has_values(conditions : Array(SectionCondition), lines : Array(String)) : Bool
      conditions.each do |condition|
        matched = false
        lines.each do |line|
          match = match_option(condition.option, line, false)
          if match && (condition.values.empty? || condition.values.includes?(match.value))
            matched = true
            break
          end
        end
        return false unless matched
      end
      true
    end

    # The present-state first pass: edit all lines whose parsed value is in
    # values[], consuming each matched value; with allow_no_value and an empty
    # values list the first matching line becomes a bare option line and the
    # loop stops.
    private def present_option_pass(changed : Bool, msg : String, section_lines : Array(String),
                                    changed_lines : Array(Int32), option : String, values : Array(String),
                                    allow_no_value : Bool, no_extra_spaces : Bool, ignore_spaces : Bool,
                                    modify_inactive_option : Bool) : {Bool, String, Bool}
      option_no_value_present = false
      index = 0
      while index < section_lines.size
        line = section_lines[index]
        match = match_option(option, line, !modify_inactive_option)
        if match
          if !values.empty? && values.includes?(match.value)
            matched_value = match.value
            if matched_value.empty? && allow_no_value
              newline = option
              option_no_value_present = true
            else
              newline = format_option(option, matched_value, no_extra_spaces)
            end
            changed, msg = update_section_line(option, changed, section_lines, index, changed_lines,
              ignore_spaces, newline, msg)
            if pos = values.index(matched_value)
              values.delete_at(pos)
            end
          elsif values.empty? && allow_no_value
            changed, msg = update_section_line(option, changed, section_lines, index, changed_lines,
              ignore_spaces, option, msg)
            option_no_value_present = true
            break
          end
        end
        index += 1
      end
      {changed, msg, option_no_value_present}
    end

    private def update_section_line(option : String, changed : Bool, section_lines : Array(String),
                                    index : Int32, changed_lines : Array(Int32), ignore_spaces : Bool,
                                    newline : String, msg : String) : {Bool, String}
      option_changed : Bool? = nil
      if ignore_spaces
        old_match = match_option(option, section_lines[index], false)
        if old_match && old_match.comment.empty?
          new_match = match_option(option, newline, false)
          option_changed = old_match.value != (new_match.try(&.value) || "")
        end
      end
      oc = option_changed
      oc = section_lines[index] != newline if oc.nil?
      if oc
        section_lines[index] = newline
      end
      changed = changed || oc
      msg = "option changed" if oc
      changed_lines[index] = 1
      {changed, msg}
    end

    # Real's exclusive override/cleanup passes: unclaimed lines absorb the
    # still-unplaced values (values.pop(0)) and leftover matching lines are
    # deleted. The cleanup range stops at index 1 like Python's range(..., 0,
    # -1), and like real it calls match_function even when option is None,
    # which is where community.general crashes with the re.escape TypeError.
    private def exclusive_passes(changed : Bool, msg : String, section_lines : Array(String),
                                 changed_lines : Array(Int32), option : String?, values : Array(String),
                                 no_extra_spaces : Bool, ignore_spaces : Bool,
                                 modify_inactive_option : Bool) : {Bool, String}
      unless values.empty?
        index = 0
        while index < section_lines.size
          if changed_lines[index] == 0
            match = match_option_checked(option, section_lines[index], !modify_inactive_option)
            if match
              opt = option.as(String)
              newline = format_option(opt, values.shift, no_extra_spaces)
              changed, msg = update_section_line(opt, changed, section_lines, index,
                changed_lines, ignore_spaces, newline, msg)
              break if values.empty?
            end
          end
          index += 1
        end
      end
      if section_lines.size > 1
        index = section_lines.size - 1
        while index >= 1
          if changed_lines[index] == 0 && match_option_checked(option, section_lines[index], !modify_inactive_option)
            section_lines.delete_at(index)
            changed_lines.delete_at(index)
            changed = true
            msg = "option changed"
          end
          index -= 1
        end
      end
      {changed, msg}
    end

    private def insert_missing_lines(changed : Bool, msg : String, section_lines : Array(String),
                                     option : String?, values : Array(String), allow_no_value : Bool,
                                     no_extra_spaces : Bool, option_no_value_present : Bool) : {Bool, String}
      return {changed, msg} if section_lines.empty?
      index = section_lines.size
      while index >= 1
        unless blank_or_comment_line?(section_lines[index - 1])
          if opt = option
            if !opt.empty? && !values.empty?
              values.reverse_each do |element|
                section_lines.insert(index, format_option(opt, element, no_extra_spaces))
                msg = "option added"
                changed = true
              end
            elsif !opt.empty? && values.empty? && allow_no_value && !option_no_value_present
              section_lines.insert(index, opt)
              msg = "option added"
              changed = true
            end
          end
          break
        end
        index -= 1
      end
      {changed, msg}
    end

    private def absent_pass(changed : Bool, msg : String, section_lines : Array(String),
                            option : String?, values : Array(String), exclusive : Bool) : {Bool, String, Array(String)}
      opt = option || ""
      if !opt.empty?
        if exclusive
          new_section_lines = section_lines.reject { |line| !match_option(opt, line, true).nil? }
          if section_lines != new_section_lines
            changed = true
            msg = "option changed"
            section_lines = new_section_lines
          end
        elsif !exclusive && !values.empty?
          new_section_lines = section_lines.reject do |line|
            if match = match_option(opt, line, true)
              values.includes?(match.value)
            else
              false
            end
          end
          if section_lines != new_section_lines
            changed = true
            msg = "option changed"
            section_lines = new_section_lines
          end
        end
      else
        if !section_lines.empty?
          section_lines = [] of String
          msg = "section removed"
          changed = true
        end
      end
      {changed, msg, section_lines}
    end

    private def match_option_checked(option : String?, line : String, active_only : Bool) : OptionMatch?
      if option.nil?
        raise OptionNoneMatchCrash.new("decoding to str: need a bytes-like object, NoneType found")
      end
      match_option(option.as(String), line, active_only)
    end

    # Python re.match pattern match_opt / match_active_opt (active drops the
    # optional #/; comment group). Group 8 is the value after '=' or end of
    # line; group 2 records whether the line was commented out.
    private def match_option(option : String, line : String, active_only : Bool) : OptionMatch?
      escaped = Regex.escape(option)
      comment_group = active_only ? "()" : "([#;]?)"
      regex = Regex.new("\\A( |\\t)*#{comment_group}( |\\t)*(#{escaped})( |\\t)*(=|$)( |\\t)*(.*)")
      match = regex.match(line)
      return nil unless match
      OptionMatch.new(match[8]? || "", match[2]? || "")
    end

    private def blank_or_comment_line?(line : String) : Bool
      rest = line.lstrip(" \t")
      rest.empty? || rest.starts_with?('#') || rest.starts_with?(';')
    end

    private def format_option(option : String, value : String, no_extra_spaces : Bool) : String
      no_extra_spaces ? "#{option}=#{value}" : "#{option} = #{value}"
    end

    private def backup_local(path : String) : String
      return "" unless File.exists?(path)
      timestamp = Time.local.to_s("%Y-%m-%d@%H:%M:%S")
      backup = "#{path}.#{PluginInvocation.serial}.#{timestamp}~"
      File.copy(path, backup)
      if st = raw_stat(path)
        File.chmod(backup, (st.st_mode & 0o7777).to_i)
        begin
          File.chown(backup, st.st_uid.to_i, st.st_gid.to_i)
        rescue File::Error
        end
      end
      backup
    end

    # Real do_ini writes through tempfile.mkstemp + module.atomic_move:
    # os.rename replaces a symlink at dest with a regular file (follow=false),
    # breaks hard links, preserves the old destination's mode/owner, and a
    # newly created destination gets 0666 & ~umask. A plain File.write would
    # follow the symlink, keep its mode 0644, and modify hardlinked siblings.
    private def write_atomic(dest : String, content : String) : Nil
      dir = File.dirname(dest)
      Dir.mkdir_p(dir) unless Dir.exists?(dir)
      existed = File.exists?(dest)
      old_stat = existed ? raw_stat(dest) : nil
      temp = File.join(dir, ".#{File.basename(dest)}.krikri-#{Process.pid}-#{Random::Secure.hex(6)}.tmp")
      begin
        File.open(temp, "w", 0o666) { |file| file.print(content) }
        if st = old_stat
          File.chmod(temp, (st.st_mode & 0o7777).to_i)
          begin
            File.chown(temp, st.st_uid.to_i, st.st_gid.to_i)
          rescue File::Error
          end
        end
        File.rename(temp, dest)
      rescue ex
        File.delete(temp) if File.exists?(temp)
        raise ex
      end
    end

    private def missing_param(name : String) : PluginResult
      PluginResult.new(changed: false, failed: true, msg: "Missing required parameter: #{name}")
    end

    # AnsibleModule._handle_aliases warn()s once when the task spelled both
    # an option and its alias; every exit_json/fail_json result carries the
    # warning list (an uncaught module crash rebuilds the result without it).
    private def attach_alias_warning(result : PluginResult) : PluginResult
      warning = @alias_warning
      return result unless warning
      return result if ModuleCrashWording.crash_msg?(result.msg)
      existing = result.extra["warnings"]?.try(&.as_a?) || [] of JSON::Any
      result.extra["warnings"] = JSON::Any.new(existing + [JSON::Any.new(warning)])
      result
    end
  end
end

input = STDIN.gets_to_end
config = JSON.parse(input)
plugin = Krikri::IniFilePlugin.new(config)
plugin.run
