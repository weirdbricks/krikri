#!/usr/bin/env crystal

require "json"
require "../src/krikri/base_plugin"
require "../src/krikri/plugin_helpers/ansible_arg_validation"
require "../src/krikri/plugin_helpers/get_bin_path"

module Krikri
  # Filesystem plugin - creates (or wipes) a filesystem via the
  # appropriate `mkfs.*`/`mkswap`/`pvcreate` command, matching
  # community.general.filesystem 12.5.0 against ansible-core 2.21.6.
  #
  # The module is a straight port of filesystem.py's per-fstype class
  # table: argument-spec validation (alias warnings, mutually exclusive
  # resizefs|uuid, missing dev, bool types, choices, required_if,
  # unsupported params) runs first; the module body then checks the
  # device's existence, reads blkid's TYPE, instantiates the fstype class
  # (which for btrfs/f2fs probes its mkfs binary and version), enforces
  # uuid support, and takes the idempotent / resize / uuid / force /
  # recreate / wipefs branch. Every command is run through the same
  # run_command(check_rc=True) failure shape roles read after
  # ignore_errors (issues #1855, #1856).
  class FilesystemPlugin < BasePlugin
    include PluginHelpers::AnsibleArgValidation

    # dev's `aliases=['device']` and fstype's `aliases=['type']` in
    # filesystem.py's argument_spec.
    PARAM_ALIASES = {
      "dev"    => ["device"],
      "fstype" => ["type"],
    }

    # Argument-spec declaration order (unsupported-parameters message
    # sorts the names anyway; the order still mirrors the module).
    SPEC = {
      "state"    => [] of String,
      "fstype"   => ["type"],
      "dev"      => ["device"],
      "opts"     => [] of String,
      "force"    => [] of String,
      "resizefs" => [] of String,
      "uuid"     => [] of String,
    }

    FSTYPE_KEYS = %w[bcachefs btrfs ext2 ext3 ext4 ext4dev f2fs lvm ocfs2 reiserfs vfat xfs swap ufs]

    LANG_ENV = {"LANG" => "C", "LC_ALL" => "C", "LC_MESSAGES" => "C"}

    # Raised by the per-fstype size parsers in the branches where the
    # module's own `raise ValueError(repr(out))` would fire.
    private class ParseOutputError < Exception
    end

    private class Driver
      getter class_name : String
      getter mkfs : String
      property force_flags : Array(String)
      getter info : String?
      getter grow : String?
      getter grow_slack : Int64
      getter grow_max_space_flags : Array(String)
      getter? grow_mountpoint_only : Bool
      getter change_uuid : String?
      getter change_uuid_option : String?
      getter? change_uuid_has_arg : Bool
      getter mkfs_set_uuid_options : Array(String)?
      getter mkfs_set_uuid_extra : Array(String)

      def initialize(
        @class_name : String,
        @mkfs : String,
        @force_flags : Array(String) = [] of String,
        @info : String? = nil,
        @grow : String? = nil,
        @grow_slack : Int64 = 0_i64,
        @grow_max_space_flags : Array(String) = [] of String,
        @grow_mountpoint_only : Bool = false,
        @change_uuid : String? = nil,
        @change_uuid_option : String? = "-U",
        @change_uuid_has_arg : Bool = true,
        @mkfs_set_uuid_options : Array(String)? = nil,
        @mkfs_set_uuid_extra : Array(String) = [] of String,
      )
      end
    end

    @alias_warnings = [] of String
    @module_warnings = [] of String

    def initialize(config : JSON::Any)
      super(config)
      @alias_warnings = compute_alias_warnings
      resolve_param_aliases!(PARAM_ALIASES)
    end

    private def compute_alias_warnings : Array(String)
      SPEC.compact_map do |canonical, aliases|
        next nil unless @params.has_key?(canonical)
        alias_name = aliases.find { |name| @params.has_key?(name) }
        alias_name ? "Both option #{canonical} and its alias #{alias_name} are set." : nil
      end
    end

    def finalize_result(result : PluginResult) : PluginResult
      result = super
      texts = @alias_warnings + @module_warnings
      return result if texts.empty?
      existing = result.extra["warnings"]?.try(&.as_a?) || [] of JSON::Any
      existing.each do |entry|
        text = entry.as_s? || entry.to_s
        texts << text unless texts.includes?(text)
      end
      result.extra["warnings"] = JSON::Any.new(texts.map { |text| JSON::Any.new(text) })
      result
    end

    def execute : PluginResult # ameba:disable Metrics/CyclomaticComplexity
      if err = validate_arguments
        return err
      end

      raw_dev = @params["dev"]? || ""
      dev = expand_tilde(expand_dollar_vars(raw_dev))
      state = @params["state"]? || "present"
      fstype = @params["fstype"]?
      force = bool_value("force", false)
      resizefs = bool_value("resizefs", false)
      check_mode = true?(@params["_ansible_check_mode"]?)
      # Python's `if opts is not None: opts.split()` and falsy empty uuid
      # both collapse to the same absent value on the plugin's string wire.
      opts_raw = @params["opts"]?
      mkfs_opts = opts_raw ? opts_raw.split : [] of String
      uuid_raw = @params["uuid"]?
      uuid = uuid_raw && !uuid_raw.empty? ? uuid_raw : nil

      exists_result = remote_exec("test -e #{shell_quote(dev)}")
      unless exists_result[:exit_code] == 0
        return missing_device_result(dev, state)
      end

      blkid_name = "blkid"
      blkid = find_required_binary(blkid_name)
      return missing_binary_result(blkid_name) unless blkid

      blkid_argv = [blkid, "-c", "/dev/null", "-o", "value", "-s", "TYPE", dev]
      blkid_result = run_argv(blkid_argv)
      current_fs = blkid_result[:stdout].strip

      return absent_result(dev, current_fs, check_mode) if state == "absent"

      # state's choices leave only "present" here, and required_if
      # already guaranteed fstype for present.
      unless fstype
        return PluginResult.new(changed: false, failed: true,
          msg: "state is present but all of the following are missing: fstype")
      end

      mapped_fstype = fstype == "lvm" ? "LVM2_member" : fstype
      driver = driver_for(mapped_fstype)
      unless driver
        return PluginResult.new(changed: false, failed: true,
          msg: "module does not support this filesystem (#{mapped_fstype}) yet.")
      end

      if init_failure = instantiate_driver(driver)
        return init_failure
      end

      if uuid && driver.change_uuid.nil? && driver.mkfs_set_uuid_options.nil?
        return PluginResult.new(changed: false, failed: true,
          msg: "module does not support UUID option for this filesystem (#{mapped_fstype}) yet.")
      end

      same_fs = !current_fs.empty? && class_for_fstype_key(current_fs) == driver.class_name
      if same_fs && !resizefs && uuid.nil? && !force
        return fs_success(false)
      elsif same_fs
        if resizefs
          unless driver.grow
            return PluginResult.new(changed: false, failed: true,
              msg: "module does not support resizing #{mapped_fstype} filesystem yet.")
          end
          grow_result = grow(driver, dev, check_mode)
          return grow_result if grow_result.is_a?(PluginResult)
          return PluginResult.new(changed: true, failed: false,
            msg: grow_result.as(String), include_empty_msg: true)
        elsif given_uuid = uuid
          change_result = change_uuid(driver, given_uuid, dev, check_mode)
          return change_result if change_result.is_a?(PluginResult)
          return PluginResult.new(changed: true, failed: false,
            msg: change_result.as(String), include_empty_msg: true)
        end
      elsif !current_fs.empty? && !force
        return already_used_result(dev, current_fs, blkid_result[:exit_code], blkid_result[:stderr])
      end

      if create_failure = create_filesystem(driver, mkfs_opts, dev, uuid, check_mode)
        return create_failure
      end
      fs_success(true)
    end

    private def driver_for(key : String) : Driver? # ameba:disable Metrics/CyclomaticComplexity
      case key
      when "bcachefs"
        Driver.new("Bcachefs", "mkfs.bcachefs", ["--force"], "bcachefs", "bcachefs", 0_i64,
          ["device", "resize"], false, nil, nil, true, ["-U", "--uuid"])
      when "ext2"
        Driver.new("Ext2", "mkfs.ext2", ["-F"], "tune2fs", "resize2fs", 0_i64, [] of String, false,
          "tune2fs", "-U", true, ["-U"])
      when "ext3"
        Driver.new("Ext3", "mkfs.ext3", ["-F"], "tune2fs", "resize2fs", 0_i64, [] of String, false,
          "tune2fs", "-U", true, ["-U"])
      when "ext4", "ext4dev"
        Driver.new("Ext4", key == "ext4" ? "mkfs.ext4" : "mkfs.ext4", ["-F"], "tune2fs", "resize2fs",
          0_i64, [] of String, false, "tune2fs", "-U", true, ["-U"])
      when "f2fs"
        Driver.new("F2fs", "mkfs.f2fs", [] of String, "dump.f2fs", "resize.f2fs")
      when "reiserfs"
        Driver.new("Reiserfs", "mkfs.reiserfs", ["-q"])
      when "xfs"
        Driver.new("XFS", "mkfs.xfs", ["-f"], "xfs_info", "xfs_growfs", 64_i64 * 4096 - 1,
          [] of String, true, "xfs_admin", "-U", true, nil)
      when "btrfs"
        Driver.new("Btrfs", "mkfs.btrfs", [] of String, "btrfs", "btrfs", 0_i64,
          ["filesystem", "resize", "max"], true)
      when "vfat"
        Driver.new("VFAT", "mkfs.vfat", [] of String, "fatresize", "fatresize", 0_i64,
          ["-s", "max"])
      when "ocfs2"
        Driver.new("Ocfs2", "mkfs.ocfs2", ["-Fx"])
      when "LVM2_member"
        Driver.new("LVM", "pvcreate", ["-f"], "pvs", "pvresize", 0_i64, [] of String, false,
          "pvchange", "-u", false, ["-u", "--uuid"], ["--norestorefile"])
      when "swap"
        Driver.new("Swap", "mkswap", ["-f"])
      when "ufs"
        Driver.new("UFS", "newfs", [] of String, "dumpfs", "growfs", 0_i64, ["-y"])
      end
    end

    # FILESYSTEMS.get(name)'s class identity for a blkid TYPE (the
    # friendly lvm key is not a blkid TYPE, so it maps to nil).
    private def class_for_fstype_key(key : String) : String? # ameba:disable Metrics/CyclomaticComplexity
      case key
      when "bcachefs"        then "Bcachefs"
      when "ext2"            then "Ext2"
      when "ext3"            then "Ext3"
      when "ext4", "ext4dev" then "Ext4"
      when "f2fs"            then "F2fs"
      when "reiserfs"        then "Reiserfs"
      when "xfs"             then "XFS"
      when "btrfs"           then "Btrfs"
      when "vfat"            then "VFAT"
      when "ocfs2"           then "Ocfs2"
      when "LVM2_member"     then "LVM"
      when "swap"            then "Swap"
      when "ufs"             then "UFS"
      end
    end

    # Btrfs.__init__ and F2fs.__init__ run before the same-fs/idempotency
    # branches (even in check mode): both resolve their mkfs binary with
    # get_bin_path(required=True), then probe its output to decide whether
    # the -f force flag belongs on the create argv.
    private def instantiate_driver(driver : Driver) : PluginResult?
      case driver.class_name
      when "Btrfs"
        mkfs = find_required_binary(driver.mkfs)
        return missing_binary_result(driver.mkfs) unless mkfs
        argv = [mkfs, "--version"]
        res = run_argv(argv)
        return check_rc_failure(argv, res) unless res[:exit_code] == 0
        match = res[:stdout].match(/ v([0-9.]+)/) || res[:stderr].match(/ v([0-9.]+)/)
        if m = match
          driver.force_flags = ["-f"] if loose_version_gte?(m[1], "3.12")
        else
          driver.force_flags = ["-f"]
          @module_warnings << "Unable to identify mkfs.btrfs version (#{python_repr(res[:stdout])}, #{python_repr(res[:stderr])})"
        end
      when "F2fs"
        mkfs = find_required_binary(driver.mkfs)
        return missing_binary_result(driver.mkfs) unless mkfs
        res = run_argv([mkfs, "/dev/null"], env: LANG_ENV)
        if m = res[:stdout].match(/F2FS-tools: mkfs\.f2fs Ver: ([0-9.]+) \(/)
          driver.force_flags = ["-f"] if loose_version_gte?(m[1], "1.9.0")
        end
      end
      nil
    end

    private def mkfs_opts_with_uuid(driver : Driver, opts_in : Array(String), uuid : String?) : Array(String)
      opts = opts_in.dup
      if given_uuid = uuid
        if uuid_opts = driver.mkfs_set_uuid_options
          if (uuid_opts & opts).empty?
            opts += [uuid_opts[0], given_uuid] + driver.mkfs_set_uuid_extra
          end
        end
      end
      opts
    end

    private def create_filesystem(driver : Driver, opts_in : Array(String), dev : String,
                                  uuid : String?, check_mode : Bool) : PluginResult?
      return nil if check_mode
      opts = mkfs_opts_with_uuid(driver, opts_in, uuid)

      mkfs = find_required_binary(driver.mkfs)
      return missing_binary_result(driver.mkfs) unless mkfs
      argv = [mkfs] + driver.force_flags + opts + [dev]
      res = run_argv(argv)
      return check_rc_failure(argv, res) unless res[:exit_code] == 0

      # XFS has no MKFS_SET_UUID_OPTIONS; create() runs mkfs and then
      # change_uuid() (xfs_admin -U) as a second command, ignoring stdout.
      if (given_uuid = uuid) && (change = driver.change_uuid) && driver.mkfs_set_uuid_options.nil?
        exe = find_required_binary(change)
        return missing_binary_result(change) unless exe
        option = driver.change_uuid_option || "-U"
        argv2 = driver.change_uuid_has_arg? ? [exe, option, given_uuid, dev] : [exe, option, dev]
        res2 = run_argv(argv2)
        return check_rc_failure(argv2, res2) unless res2[:exit_code] == 0
      end
      nil
    end

    private def change_uuid(driver : Driver, uuid : String, dev : String, check_mode : Bool) : PluginResult | String
      if check_mode
        # filesystem.py's own `exit_json(change=True, msg=...)` spelling:
        # the extra `change` key (not `changed`) leaves the task ok.
        res = PluginResult.new(changed: false, failed: false,
          msg: "Changing #{driver.class_name} filesystem UUID on device #{dev}",
          change: true)
        res.key_order = ["change", "msg", "changed"]
        return res
      end

      change = driver.change_uuid
      unless change
        # real's change_uuid_cmd passes CHANGE_UUID=None to get_bin_path,
        # whose os.path.join raises this TypeError (bcachefs has create-time
        # UUID options but no post-create uuid reset command).
        return PluginResult.module_crash("join() argument must be str, bytes, or os.PathLike object, not 'NoneType'")
      end
      exe = find_required_binary(change)
      return missing_binary_result(change) unless exe
      option = driver.change_uuid_option || "-U"
      argv = driver.change_uuid_has_arg? ? [exe, option, uuid, dev] : [exe, option, dev]
      res = run_argv(argv)
      return check_rc_failure(argv, res) unless res[:exit_code] == 0
      res[:stdout]
    end

    private def grow(driver : Driver, dev : String, check_mode : Bool) : PluginResult | String
      devsize = device_size(dev)
      return devsize if devsize.is_a?(PluginResult)

      begin
        fssize = get_fs_size(driver, dev)
      rescue ParseOutputError
        return size_parse_failure(driver, dev)
      end
      return fssize if fssize.is_a?(PluginResult)

      fssize_value = fssize.as(Int64)
      devsize_value = devsize.as(Int64)
      if fssize_value + driver.grow_slack >= devsize_value
        return PluginResult.new(changed: false, failed: false,
          msg: "#{driver.class_name} filesystem is using the whole device #{dev}")
      end
      if check_mode
        return PluginResult.new(changed: true, failed: false,
          msg: "resizing filesystem #{driver.class_name} on device #{dev}")
      end

      grow_target = dev
      if driver.grow_mountpoint_only?
        mountpoint = mountpoint_string(get_mountpoint(dev))
        return mountpoint if mountpoint.is_a?(PluginResult)
        if mountpoint.empty?
          return PluginResult.new(changed: false, failed: true,
            msg: "#{dev} needs to be mounted for #{driver.class_name} operations")
        end
        grow_target = mountpoint
      end

      grow_name = driver.grow
      unless grow_name
        return PluginResult.new(changed: false, failed: true,
          msg: "module does not support resizing #{driver.class_name.downcase} filesystem yet")
      end
      exe = find_required_binary(grow_name)
      return missing_binary_result(grow_name) unless exe
      argv = [exe] + driver.grow_max_space_flags + [grow_target]
      res = run_argv(argv)
      return check_rc_failure(argv, res) unless res[:exit_code] == 0
      res[:stdout]
    end

    private def device_size(dev : String) : Int64 | PluginResult
      if remote_exec("test -b #{shell_quote(dev)}")[:exit_code] == 0
        blockdev = find_required_binary("blockdev")
        return missing_binary_result("blockdev") unless blockdev
        argv = [blockdev, "--getsize64", dev]
        res = run_argv(argv)
        return check_rc_failure(argv, res) unless res[:exit_code] == 0
        return parse_py_int(res[:stdout]) || 0_i64
      elsif remote_exec("test -f #{shell_quote(dev)}")[:exit_code] == 0
        res = remote_exec("stat -c %s -- #{shell_quote(dev)}")
        return parse_py_int(res[:stdout]) || 0_i64 if res[:exit_code] == 0
      end
      PluginResult.new(changed: false, failed: true, msg: "Target device not supported: #{dev}")
    end

    private def get_mountpoint(dev : String) : String? | PluginResult
      findmnt = find_required_binary("findmnt")
      return missing_binary_result("findmnt") unless findmnt
      res = run_argv([findmnt, "--mtab", "--noheadings", "--output", "TARGET", "--source", dev])
      return nil unless res[:exit_code] == 0
      output = res[:stdout]
      if index = output.index('\n')
        output[0...index]
      else
        output
      end
    end

    private def mountpoint_string(value : String? | PluginResult) : String | PluginResult
      return value if value.is_a?(PluginResult)
      value.is_a?(String) ? value : ""
    end

    private def get_fs_size(driver : Driver, dev : String) : Int64 | PluginResult # ameba:disable Metrics/CyclomaticComplexity
      case driver.class_name
      when "Ext2", "Ext3", "Ext4"
        exe = find_required_binary("tune2fs")
        return missing_binary_result("tune2fs") unless exe
        argv = [exe, "-l", dev]
        res = run_argv(argv, env: LANG_ENV)
        return check_rc_failure(argv, res) unless res[:exit_code] == 0
        parse_ext_size(res[:stdout])
      when "XFS"
        exe = find_required_binary("xfs_info")
        return missing_binary_result("xfs_info") unless exe
        mountpoint = mountpoint_string(get_mountpoint(dev))
        return mountpoint if mountpoint.is_a?(PluginResult)
        target = mountpoint.empty? ? dev : mountpoint
        argv = [exe, target]
        res = run_argv(argv, env: LANG_ENV)
        return check_rc_failure(argv, res) unless res[:exit_code] == 0
        parse_xfs_size(res[:stdout])
      when "Bcachefs"
        exe = find_required_binary("bcachefs")
        return missing_binary_result("bcachefs") unless exe
        argv = [exe, "show-super", dev]
        res = run_argv(argv)
        return check_rc_failure(argv, res) unless res[:exit_code] == 0
        parse_bcachefs_size(res[:stdout])
      when "Btrfs"
        mountpoint = mountpoint_string(get_mountpoint(dev))
        return mountpoint if mountpoint.is_a?(PluginResult)
        if mountpoint.empty?
          return PluginResult.new(changed: false, failed: true,
            msg: "#{dev} needs to be mounted for Btrfs operations")
        end
        exe = find_required_binary("btrfs")
        return missing_binary_result("btrfs") unless exe
        argv = [exe, "filesystem", "usage", "-b", mountpoint]
        res = run_argv(argv)
        return check_rc_failure(argv, res) unless res[:exit_code] == 0
        parse_btrfs_size(res[:stdout])
      when "F2fs"
        exe = find_required_binary("dump.f2fs")
        return missing_binary_result("dump.f2fs") unless exe
        argv = [exe, dev]
        res = run_argv(argv, env: LANG_ENV)
        return check_rc_failure(argv, res) unless res[:exit_code] == 0
        parse_f2fs_size(res[:stdout])
      when "VFAT"
        exe = find_required_binary("fatresize")
        return missing_binary_result("fatresize") unless exe
        argv = [exe, "--info", dev]
        res = run_argv(argv, env: LANG_ENV)
        return check_rc_failure(argv, res) unless res[:exit_code] == 0
        parse_vfat_size(res[:stdout])
      when "LVM"
        exe = find_required_binary("pvs")
        return missing_binary_result("pvs") unless exe
        argv = [exe, "--noheadings", "-o", "pv_size", "--units", "b", "--nosuffix", dev]
        res = run_argv(argv)
        return check_rc_failure(argv, res) unless res[:exit_code] == 0
        @last_parse_output = python_repr(res[:stdout])
        parse_py_int(res[:stdout]) || raise ParseOutputError.new
      when "UFS"
        exe = find_required_binary("dumpfs")
        return missing_binary_result("dumpfs") unless exe
        argv = [exe, dev]
        res = run_argv(argv, env: LANG_ENV)
        return check_rc_failure(argv, res) unless res[:exit_code] == 0
        parse_ufs_size(res[:stdout])
      else
        PluginResult.new(changed: false, failed: true,
          msg: "module does not support resizing #{driver.class_name} filesystem yet")
      end
    rescue ParseOutputError
      size_parse_failure(driver, dev)
    end

    private def size_parse_failure(driver : Driver, dev : String) : PluginResult
      info = driver.info || driver.class_name.downcase
      @module_warnings << "unable to process #{info} output '#{@last_parse_output}'"
      PluginResult.new(changed: false, failed: true, msg: "unable to process #{info} output for #{dev}")
    end

    @last_parse_output = ""

    private def parse_ext_size(output : String) : Int64
      @last_parse_output = python_repr(output)
      block_count = nil
      block_size = nil
      output.each_line do |line|
        if line.includes?("Block count:")
          block_count = parse_py_int(line.split(':', 2)[1]?) || raise ParseOutputError.new
        elsif line.includes?("Block size:")
          block_size = parse_py_int(line.split(':', 2)[1]?) || raise ParseOutputError.new
        end
        break if block_count && block_size
      end
      size = block_size || raise ParseOutputError.new
      count = block_count || raise ParseOutputError.new
      size * count
    end

    private def parse_xfs_size(output : String) : Int64 # ameba:disable Metrics/CyclomaticComplexity
      @last_parse_output = python_repr(output)
      block_size = nil
      block_count = nil
      output.each_line do |line|
        col = line.split('=')
        if col.size > 0 && col[0].strip == "data"
          if col.size > 1 && col[1].strip == "bsize"
            tokens = col.size > 2 ? col[2].split : [] of String
            raise ParseOutputError.new if tokens.empty?
            block_size = parse_py_int(tokens[0]) || raise ParseOutputError.new
          end
          if col.size > 2
            tokens = col[2].split
            if tokens.size > 1 && tokens[1] == "blocks"
              raise ParseOutputError.new if col.size <= 3
              block_count = parse_py_int(col[3].split(',')[0]) || raise ParseOutputError.new
            end
          end
        end
        break if block_size && block_count
      end
      size = block_size || raise ParseOutputError.new
      count = block_count || raise ParseOutputError.new
      size * count
    end

    private def parse_bcachefs_size(output : String) : Int64
      @last_parse_output = python_repr(output)
      binary_units = %w[B KiB MiB GiB TiB PiB EiB ZiB YiB]
      decimal_units = %w[B kB MB GB TB PB EB ZB YB]
      output.each_line do |line|
        next unless line.includes?("Size: ")
        parts = line.split
        raise ParseOutputError.new if parts.size < 3
        unit = parts[2]
        if index = binary_units.index(unit)
          base = 1024_i64
          exp = index
        elsif index = decimal_units.index(unit)
          base = 1000_i64
          exp = index
        else
          raise ParseOutputError.new
        end
        if exp == 0
          value = parse_py_int(parts[1]) || raise ParseOutputError.new
          return value
        else
          value = parts[1].to_f64? || raise ParseOutputError.new
          return (value * (base.to_f64 ** exp)).to_i64
        end
      end
      raise ParseOutputError.new
    end

    private def parse_btrfs_size(output : String) : Int64
      @last_parse_output = python_repr(output)
      output.each_line do |line|
        next unless line.includes?("Device size")
        parts = line.split
        raise ParseOutputError.new if parts.empty?
        return parse_py_int(parts[-1]) || raise ParseOutputError.new
      end
      raise ParseOutputError.new
    end

    private def parse_f2fs_size(output : String) : Int64
      @last_parse_output = python_repr(output)
      sector_size = nil
      sector_count = nil
      output.each_line do |line|
        if line.includes?("Info: sector size = ")
          parts = line.split
          raise ParseOutputError.new if parts.size <= 4
          sector_size = parse_py_int(parts[4]) || raise ParseOutputError.new
        elsif line.includes?("Info: total FS sectors = ")
          parts = line.split
          raise ParseOutputError.new if parts.size <= 5
          sector_count = parse_py_int(parts[5]) || raise ParseOutputError.new
        end
        break if sector_size && sector_count
      end
      sector = sector_size || raise ParseOutputError.new
      count = sector_count || raise ParseOutputError.new
      sector * count
    end

    private def parse_vfat_size(output : String) : Int64
      @last_parse_output = python_repr(output)
      output.each_line.with_index do |line, index|
        next if index == 0
        parts = line.split(':', 2)
        next if parts.size < 2
        param = parts[0].strip
        if param == "Size" || param == "Cur size"
          return parse_py_int(parts[1]) || raise ParseOutputError.new
        end
      end
      raise ParseOutputError.new
    end

    private def parse_ufs_size(output : String) : Int64
      @last_parse_output = python_repr(output)
      fragmentsize = nil
      providersize = nil
      output.each_line do |line|
        if line.starts_with?("fsize")
          parts = line.split
          raise ParseOutputError.new if parts.size <= 1
          fragmentsize = parse_py_int(parts[1]) || raise ParseOutputError.new
        elsif line.includes?("providersize")
          parts = line.split
          raise ParseOutputError.new if parts.empty?
          providersize = parse_py_int(parts[-1]) || raise ParseOutputError.new
        end
        break if fragmentsize && providersize
      end
      fragment = fragmentsize || raise ParseOutputError.new
      provider = providersize || raise ParseOutputError.new
      fragment * provider
    end

    private def parse_py_int(text : String?) : Int64?
      return nil unless text
      stripped = text.strip
      return nil if stripped.empty?
      stripped.to_i64?
    end

    private def loose_version_gte?(version : String, minimum : String) : Bool
      current = version.scan(/\d+/).map(&.[0].to_i)
      required = minimum.scan(/\d+/).map(&.[0].to_i)
      [current.size, required.size].max.times do |index|
        left = current[index]? || 0
        right = required[index]? || 0
        return true if left > right
        return false if left < right
      end
      true
    end

    private def python_repr(text : String) : String
      quote = text.includes?('\'') && !text.includes?('"') ? '"' : '\''
      String.build do |io|
        io << quote
        text.each_char do |char|
          case char
          when '\\'  then io << "\\\\"
          when '\n'  then io << "\\n"
          when '\r'  then io << "\\r"
          when '\t'  then io << "\\t"
          when quote then io << '\\' << quote
          else            io << char
          end
        end
        io << quote
      end
    end

    # AnsibleModule setup surface (live-verified against 2.21.6): error
    # selection follows ArgumentSpecValidator.validate()'s own order -
    # mutually exclusive, missing required, types (spec order), choices
    # (spec order), required_if, unsupported last.
    private def validate_arguments : PluginResult? # ameba:disable Metrics/CyclomaticComplexity
      if failure = PluginHelpers::AnsibleArgValidation.mutually_exclusive_failure(@params, [["resizefs", "uuid"]])
        return failure
      end

      return missing_required_error(["dev"]) unless @params.has_key?("dev")

      {"force", "resizefs"}.each do |param|
        next unless @params.has_key?(param)
        if msg = bool_param_error_msg(param, bool_param_raw(param))
          return PluginResult.new(changed: false, failed: true, msg: msg)
        end
      end

      if @params.has_key?("state")
        state = @params["state"]
        unless ["present", "absent"].includes?(state)
          return choices_error("state", %w[present absent], state)
        end
      end

      if @params.has_key?("fstype")
        fstype_value = explicit_null_param?("fstype") ? "None" : @params["fstype"]
        unless FSTYPE_KEYS.includes?(fstype_value)
          return choices_error("fstype", FSTYPE_KEYS.sort, fstype_value)
        end
      end

      state = @params["state"]? || "present"
      if state == "present" && !@params.has_key?("fstype")
        return PluginResult.new(changed: false, failed: true,
          msg: "state is present but all of the following are missing: fstype")
      end

      if unsupported = unsupported_param_keys(@params, SPEC)
        unless unsupported.empty?
          return unsupported_params_error("community.general.filesystem", unsupported, SPEC)
        end
      end
      nil
    end

    private def bool_param_raw(key : String) : JSON::Any
      if explicit_null_param?(key)
        JSON::Any.new(nil)
      elsif native = non_string_param(key)
        native
      else
        JSON::Any.new(@params[key])
      end
    end

    private def bool_value(key : String, default : Bool) : Bool
      if explicit_null_param?(key)
        return default
      end
      if native = non_string_param(key)
        case native.raw
        when Bool    then return native.as_bool
        when Int64   then return native.as_i64 != 0
        when Float64 then return native.as_f != 0.0
        end
      end
      raw = @params[key]?
      return default unless raw
      PluginHelpers::BoolConversion::TRUE_STRINGS.includes?(raw.downcase.strip)
    end

    private def run_argv(argv : Array(String), env : Hash(String, String)? = nil) : NamedTuple(exit_code: Int32, stdout: String, stderr: String)
      command = argv.map { |item| Shell.quote_arg(item) }.join(' ')
      remote_exec(command, extra_env: env)
    end

    private def missing_device_result(dev : String, state : String) : PluginResult
      if state == "present"
        PluginResult.new(changed: false, failed: true, msg: "Device #{dev} not found.")
      else
        # Real state=absent dev-not-found exits exit_json(msg=msg): the
        # module dict carries only msg, and the controller backfills
        # changed:false after it - live-verified 2.19.11 wire order
        # [msg, changed].
        PluginResult.new(changed: false, failed: false, msg: "Device #{dev} not found.",
          key_order: ["msg", "changed"])
      end
    end

    # Real filesystem.py's success exits are exit_json(changed=changed)
    # with no msg key at all (absent: unchanged/wipefs; present:
    # already-same-fs/create) - live-verified 2.19.11.
    private def fs_success(changed : Bool) : PluginResult
      PluginResult.new(changed: changed, failed: false, key_order: ["changed"])
    end

    private def absent_result(dev : String, current_fs : String, check_mode : Bool) : PluginResult
      return fs_success(false) if current_fs.empty?
      return fs_success(true) if check_mode

      wipefs = find_required_binary("wipefs")
      return missing_binary_result("wipefs") unless wipefs

      argv = [wipefs, "--all", dev]
      wipe_result = run_argv(argv)
      unless wipe_result[:exit_code] == 0
        return check_rc_failure(argv, wipe_result)
      end
      fs_success(true)
    end

    # basic.py's run_command(check_rc=True) exit: fail_json(msg=the
    # rstripped stderr, cmd=the shlex-quoted argv, rc/stdout/stderr and the
    # controller's *_lines). Real filesystem.py lets that shape through
    # untouched for both mkfs and wipefs - it never wraps the tool's own
    # message in a "<cmd> failed: " label, and a role that ignores the
    # error still reads `msg`/`rc`/`cmd`/`stderr` from the registered
    # result (kpg 000010-multi-flatpak-happy, issue #1855).
    private def check_rc_failure(
      argv : Array(String),
      result : NamedTuple(exit_code: Int32, stdout: String, stderr: String),
    ) : PluginResult
      PluginResult.new(changed: false, failed: true,
        msg: result[:stderr].rstrip,
        cmd: argv.map { |itm| Shell.quote_arg(itm) }.join(' '),
        rc: result[:exit_code],
        stdout: result[:stdout], stdout_lines: result[:stdout].lines.map(&.chomp),
        stderr: result[:stderr], stderr_lines: result[:stderr].lines.map(&.chomp),
        key_order: ["changed", "cmd", "msg", "rc", "stdout", "stderr", "stdout_lines", "stderr_lines"])
    end

    # Real filesystem.py's fail_json passes the blkid run_command result along
    # as rc/err kwargs (filesystem.py's `fail_json(msg=..., rc=rc, err=err)`),
    # so the registered result carries blkid's rc (0 whenever it identified a
    # filesystem at all) and its stderr (usually empty).
    private def already_used_result(
      dev : String, current_fs : String, blkid_rc : Int32, blkid_err : String,
    ) : PluginResult
      PluginResult.new(changed: false, failed: true,
        msg: "'#{dev}' is already used as #{current_fs}, use force=true to overwrite",
        rc: blkid_rc, err: blkid_err,
        key_order: %w[rc err failed msg changed exception])
    end

    # get_bin_path(MKFS, required=True): the module's own search order ($PATH
    # then the standard sbin dirs) and its failure text.
    private def missing_binary_result(name : String) : PluginResult
      PluginResult.new(changed: false, failed: true,
        msg: PluginHelpers::GetBinPath.missing_executable_error(name, @bin_searched_paths))
    end

    private def shell_quote(s : String) : String
      "'" + s.gsub("'", "'\\''") + "'"
    end
  end
end

input = STDIN.gets_to_end
config = JSON.parse(input)
plugin = Krikri::FilesystemPlugin.new(config)
plugin.run
