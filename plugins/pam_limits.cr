#!/usr/bin/env crystal

require "json"
require "../src/krikri/base_plugin"
require "../src/krikri/plugin_helpers/ansible_arg_validation"
require "../src/krikri/plugin_helpers/archive_paths"

module Krikri
  # PamLimits Plugin - Manage user PAM limits entries (limits.conf /
  # limits.d files), matching community.general.pam_limits.
  #
  # Parameters:
  #   domain: user, group (prefixed with @), *, or a range
  #   limit_type: hard, soft, or -
  #   limit_item: core, nproc, nofile, data, fsize, ...
  #   value: the limit value
  #   comment (optional): a trailing `\t#comment` on the entry's own line
  #     (matching real pam_limits.py exactly - NOT a separate line above
  #     it, and NOT applied when an existing matching entry's value is
  #     unchanged, same as Ansible's own idempotency check).
  #   dest (optional): target file (defaults to /etc/security/limits.conf,
  #     but dev-sec os_hardening writes to /etc/security/limits.d/...).
  #   check_mode: dry-run
  #
  # A matching existing entry (same domain/type/item) is updated in place
  # (preserving its own existing comment unless a new one is given);
  # otherwise a brand new entry is always appended at the true end of the
  # file - Ansible's own module has no special-casing for a `# End
  # of file` marker or any other comment line anywhere in the file, it
  # just copies every existing line through unchanged and appends after.
  # Idempotent: no write when the exact entry (domain/type/item/value) is
  # already present.
  class PamLimitsPlugin < BasePlugin
    include PluginHelpers::AnsibleArgValidation

    property? check_mode : Bool

    DEFAULT_DEST = "/etc/security/limits.conf"

    # Ansible's argument_spec, declaration order - no aliases.
    SPEC = {
      "domain"     => %w[],
      "limit_type" => %w[],
      "limit_item" => %w[],
      "value"      => %w[],
      "use_max"    => %w[],
      "use_min"    => %w[],
      "backup"     => %w[],
      "dest"       => %w[],
      "comment"    => %w[],
    }

    # Real main()'s own pam_items / pam_types lists - the choices error
    # echoes them in this order (NOT the docstring's order for
    # limit_type, which differs).
    PAM_ITEMS = ["core", "data", "fsize", "memlock", "nofile", "rss", "stack", "cpu", "nproc", "as", "maxlogins", "maxsyslogins", "priority", "locks", "sigpending", "msgqueue", "nice", "rtprio", "chroot"]
    PAM_TYPES = ["soft", "hard", "-"]

    def initialize(config : JSON::Any)
      super(config)
      @check_mode = true?(@params["_ansible_check_mode"]?)
    end

    def execute : PluginResult
      if err = validate_arguments
        return err
      end

      domain = @params["domain"]
      limit_type = @params["limit_type"]
      limit_item = @params["limit_item"]
      value = @params["value"]
      use_max = true?(@params["use_max"]?)
      use_min = true?(@params["use_min"]?)
      backup = true?(@params["backup"]?)
      comment = @params["comment"]? || ""

      # Real's argument_spec declares `dest` as type=str (not path), and
      # AnsibleModule only expanduser()s a `path` param - so a `dest:`
      # beginning with `~` reaches os.path.isfile()/
      # os.path.dirname() literally and fails the directory check with
      # "directory ~ is not writable", where expanding it here created
      # the file in the real home and reported changed (issue #2632).
      dest = @params["dest"]? || DEFAULT_DEST

      # Real main()'s pre-loop body, in its own order: the dest
      # writability check runs BEFORE the use_min/use_max mutual
      # exclusion and the value validation, and a missing dest with a
      # writable parent dir marks changed=true up front (the file gets
      # created even if the entry turns out to be a no-op append).
      changed = false
      does_not_exist = false
      if File.file?(dest)
        unless File::Info.writable?(dest)
          return PluginResult.new(changed: false, failed: true, msg: "#{dest} is not writable. Use sudo")
        end
      else
        # Python's os.path.dirname, not Crystal's File.dirname: for a
        # bare relative `dest:` real yields "" (and os.path.isdir("")
        # rejects it, so the module fails with "directory  is not
        # writable"), while File.dirname yields "." - a writable
        # directory that let a relative dest sail past this check and
        # reach the value validation instead. Found by kpg32 seed 32,
        # where 4/4 divergent pam_limits playbooks passed a relative
        # dest.
        dest_dir = PluginHelpers::ArchivePaths.python_dirname(dest)
        if File.directory?(dest_dir) && File::Info.writable?(dest_dir)
          does_not_exist = true
          changed = true
        else
          return PluginResult.new(changed: false, failed: true,
            msg: "directory #{dest_dir} is not writable (check presence, access rights, use sudo)")
        end
      end

      if use_max && use_min
        return PluginResult.new(changed: false, failed: true, msg: "Cannot use use_min and use_max at the same time.")
      end

      if err = assert_valid_value(limit_item, value, "")
        return err
      end

      # Real reads the file only when it is a regular file: `does_not_exist`
      # (its os.path.isfile() result, false for a directory) makes `lines =
      # []`, so an existing directory is never opened here - only by the
      # write below, where real's open(path, 'a') raises.
      content = does_not_exist ? "" : File.read(dest)

      backupdest = ""
      if backup && File.file?(dest)
        backupdest = backup_local(dest)
      end

      # Transliteration of real pam_limits.py's rewrite loop. Lines keep
      # their newlines (Ansible reads bytes); new_comment persists across
      # iterations exactly like the Ansible module's own variable, including
      # being repopulated from the last seen line's comment when the
      # comment param was omitted, and the "\t#" prefix being folded into
      # it permanently once an entry is written.
      lines = content.lines(chomp: false)
      new_comment = comment
      message = ""
      found = false
      out_lines = [] of String

      lines.each do |line|
        if line.starts_with?("#")
          out_lines << line
          next
        end

        newline = line.gsub(/\s+/, " ").strip
        if newline.empty?
          out_lines << line
          next
        end

        newline = newline.split("#", 2)[0]
        old_comment = line.includes?("#") ? line.split("#", 2)[1] : ""

        newline = newline.rstrip

        new_comment = old_comment if new_comment.empty?

        line_fields = newline.split(" ")
        if line_fields.size != 4
          out_lines << line
          next
        end

        line_domain = line_fields[0]
        line_type = line_fields[1]
        line_item = line_fields[2]
        actual_value = line_fields[3]

        if err = assert_valid_value(line_item, actual_value, "Invalid configuration found in '#{dest}'.")
          return err
        end

        if line_domain == domain && line_type == limit_type && line_item == limit_item
          found = true
          if value == actual_value
            message = line
            out_lines << line
            next
          end

          new_value = value
          if line_type != "nice" && line_type != "priority"
            actual_value_unlimited = ["unlimited", "infinity", "-1"].includes?(actual_value)
            value_unlimited = ["unlimited", "infinity", "-1"].includes?(value)
          else
            actual_value_unlimited = false
            value_unlimited = false
          end

          if use_max
            new_value = if actual_value_unlimited
                          actual_value
                        elsif value_unlimited
                          value
                        else
                          Math.max(value.to_i, actual_value.to_i).to_s
                        end
          end

          if use_min
            new_value = if actual_value_unlimited && value_unlimited
                          actual_value
                        elsif actual_value_unlimited
                          value
                        elsif value_unlimited
                          actual_value
                        else
                          Math.min(value.to_i, actual_value.to_i).to_s
                        end
          end

          if new_value != actual_value
            changed = true
            new_comment = "\t##{new_comment}" unless new_comment.empty?
            new_limit = "#{domain}\t#{limit_type}\t#{limit_item}\t#{new_value}#{new_comment}\n"
            message = new_limit
            out_lines << new_limit
          else
            message = line
            out_lines << line
          end
        else
          out_lines << line
        end
      end

      unless found
        changed = true
        new_comment = "\t##{new_comment}" unless new_comment.empty?
        new_limit = "#{domain}\t#{limit_type}\t#{limit_item}\t#{value}#{new_comment}\n"
        message = new_limit
        out_lines << new_limit
      end

      if changed && !@check_mode
        # Real creates a missing dest with `open(path, 'a')` and then
        # atomic_move()s the tempfile over it, so the new file lands at
        # 0666 & ~umask (basic.py's atomic_move chmods a creating move
        # that way). Crystal's File.write defaults to 0644 regardless of
        # umask, which diverged for any umask whose group/other write
        # bits are not all set (issue #2632).
        if does_not_exist
          # A dest that exists but is not a regular file (a directory):
          # real's open(path, 'a') raises, and AnsibleModule's top-level
          # handler reports the OSError's own str (issue #2632).
          if File.directory?(dest)
            return PluginResult.module_crash("[Errno 21] Is a directory: '#{dest}'")
          end
          File.write(dest, out_lines.join, perm: 0o666 & ~creation_umask)
        else
          File.write(dest, out_lines.join)
        end
      end

      # Real pam_limits.py's own result shape (verified live against
      # community.general 12.5.0 / ansible-core 2.21.6): `msg` is the
      # EFFECTIVE limits line (the new entry when changed, the existing
      # matched line when already present - trailing newline included),
      # plus a diff of the whole file (before/after content, always
      # present in the module's own res_args regardless of diff mode -
      # in check mode the after-content is the would-be file content),
      # and NO path echo. Its msg is never empty, so it always appears.
      # Wire order [changed, msg, diff, backup_file] from res_args' dict
      # order (backup_file appended last when backup: true).
      new_content = out_lines.join
      result = PluginResult.new(
        changed: changed,
        failed: false,
        msg: message,
        diff: JSON.parse({before: content, after: new_content}.to_json),
        backup_file: backupdest,
        key_order: ["changed", "msg", "diff", "backup_file"]
      )
      # Real's `if backup: backup_file = module.backup_local(dest)` runs
      # even when the dest does not exist; backup_local then returns ''
      # and res_args carries `backup_file: ""` (live-verified 2.21.6).
      # So the key follows the PARAM, not whether a copy was written.
      result.extra.delete("backup_file") unless backup
      result
    end

    # AnsibleModule setup surface: required args (sorted plural
    # wording), limit_type/limit_item choices in main()'s own list
    # order, bool conversion for the three type=bool params, then
    # unsupported params - all BEFORE the dest file is touched.
    private def validate_arguments : PluginResult?
      missing = ["domain", "limit_type", "limit_item", "value"].select { |param| !@params[param]? }
      return missing_required_error(missing) unless missing.empty?

      limit_type = @params["limit_type"]
      return choices_error("limit_type", PAM_TYPES, limit_type) unless PAM_TYPES.includes?(limit_type)

      limit_item = @params["limit_item"]
      return choices_error("limit_item", PAM_ITEMS, limit_item) unless PAM_ITEMS.includes?(limit_item)

      {"use_max", "use_min", "backup"}.each do |param|
        if raw = @params[param]?
          return bool_type_error(param, raw) unless bool_convertible?(raw)
        end
      end

      if unsupported = unsupported_param_keys(@params, SPEC)
        unless unsupported.empty?
          return unsupported_params_error("community.general.pam_limits", unsupported, SPEC)
        end
      end

      nil
    end

    # Real _assert_is_valid_value: nice/priority take a Python int() in
    # -20..19; everything else must be unlimited/infinity/-1 or a digit
    # string. prefix="" for the module's own params, and the real
    # f-string always puts a space after it (so the no-prefix message
    # starts with one).
    private def assert_valid_value(item : String, value : String, prefix : String) : PluginResult?
      if item == "nice" || item == "priority"
        # Real calls Python's int(value): surrounding whitespace, an
        # optional sign and single underscores between digits are all
        # accepted (int(' 5') == 5), so a value templated to ' 5' was
        # valid for real and rejected here (issue #2632).
        parsed = python_int(value)
        valid = parsed ? parsed >= -20 && parsed <= 19 : false
        unless valid
          return PluginResult.new(changed: false, failed: true,
            msg: "#{prefix} Value of '#{value}' for item '#{item}' is invalid. " \
                 "Value must be a number in the range -20 to 19 inclusive. " \
                 "Refer to the limits.conf(5) manual pages for more details.")
        end
      elsif !(["unlimited", "infinity", "-1"].includes?(value) || value.matches?(/\A\d+\z/))
        return PluginResult.new(changed: false, failed: true,
          msg: "#{prefix} Value of '#{value}' for item '#{item}' is invalid. " \
               "Value must either be 'unlimited', 'infinity' or -1, all of " \
               "which indicate no limit, or a limit of 0 or larger. Refer to the limits.conf(5) manual pages for " \
               "more details.")
      end
      nil
    end

    # Python's int(str) for the nice/priority range check: strip
    # surrounding whitespace, an optional sign, then decimal digits with
    # single underscores allowed between them.
    private def python_int(value : String) : Int32?
      value.strip.match(/\A([+-]?)(\d+(?:_\d+)*)\z/).try do |match|
        digits = match[2].delete("_")
        number = digits.to_i?
        next nil unless number
        match[1] == "-" ? -number : number
      end
    end

    # Naming matches Ansible's backup_local() helper: <path>.
    # <pid>.<YYYY-MM-DD@HH:MM:SS>~ (same convention the pamd plugin
    # uses). Real's backup_local computes the name but only copies when
    # not in check mode, so a --check run leaves no backup behind (issue
    # #2632).
    private def backup_local(path : String) : String
      timestamp = Time.local.to_s("%Y-%m-%d@%H:%M:%S")
      backup_path = "#{path}.#{PluginInvocation.serial}.#{timestamp}~"
      File.copy(path, backup_path) unless @check_mode
      backup_path
    end
  end
end

# Entry point
input = STDIN.gets_to_end
config = JSON.parse(input)
plugin = Krikri::PamLimitsPlugin.new(config)
plugin.run
