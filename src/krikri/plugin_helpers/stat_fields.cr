require "json"

module Krikri
  module PluginHelpers
    # StatFields - pure logic for turning a raw POSIX `stat`/`lstat` result
    # into the stat-shaped JSON hash both the `stat` and `find` plugins
    # return (`find`'s per-match dicts are documented as "see stat module
    # for full output of each dictionary", verified against
    # ansible-playbook). No I/O here - the plugin itself calls
    # `LibC.stat`/`LibC.lstat`, resolves pw_name/gr_name via
    # `System::User`/`System::Group`, and merges in readable/writeable/
    # executable/checksum/lnk_* (each needs its own syscall/read the
    # plugin makes itself).
    module StatFields
      # mode here is the *raw* st_mode (type bits + permission bits, e.g.
      # 0o100644 for a 644 regular file) - the same value `LibC::Stat#st_mode`
      # returns, not the type-stripped octal `stat -c %a` used to produce.
      #
      # atime/mtime/ctime are float seconds (tv_sec + tv_nsec / 1e9),
      # matching Python's own os.stat_result st_atime/st_mtime/st_ctime
      # float attributes that Ansible's stat/find results carry
      # through verbatim.
      #
      # block_size/blocks/disk_usage_bytes/device_type come from the same
      # stat() struct. blocks/device_type are the raw st_blocks/st_rdev
      # passthroughs (emitted unconditionally - Ansible only gates them on
      # the platform exposing st_blocks/st_rdev, which Linux always does);
      # disk_usage_bytes is st_blocks * 512, added in 2.21 immediately
      # after `blocks` (ansible-core's stat.py computes it inline in the
      # same platform-dependent loop, so the two keys are always paired).
      def self.build(
        path : String,
        mode : Int32,
        size : Int64,
        uid : Int64,
        gid : Int64,
        pw_name : String,
        gr_name : String,
        atime : Float64,
        mtime : Float64,
        ctime : Float64,
        inode : Int64,
        dev : Int64,
        nlink : Int64,
        block_size : Int64,
        blocks : Int64,
        device_type : Int64,
        flags : Int64? = nil,
        generation : Int64? = nil,
      ) : Hash(String, JSON::Any)
        special_digit = (mode >> 9) & 0o7
        owner_digit = (mode >> 6) & 0o7
        group_digit = (mode >> 3) & 0o7
        other_digit = mode & 0o7

        file_mode = mode & LibC::S_IFMT

        hash = {
          "exists"           => true,
          "path"             => path,
          "mode"             => "%04o" % (mode & 0o7777),
          "isdir"            => file_mode == LibC::S_IFDIR,
          "ischr"            => file_mode == LibC::S_IFCHR,
          "isblk"            => file_mode == LibC::S_IFBLK,
          "isreg"            => file_mode == LibC::S_IFREG,
          "isfifo"           => file_mode == LibC::S_IFIFO,
          "islnk"            => file_mode == LibC::S_IFLNK,
          "issock"           => file_mode == LibC::S_IFSOCK,
          "uid"              => uid,
          "gid"              => gid,
          "size"             => size,
          "inode"            => inode,
          "dev"              => dev,
          "nlink"            => nlink,
          "atime"            => atime,
          "mtime"            => mtime,
          "ctime"            => ctime,
          "wusr"             => (owner_digit & 2) != 0,
          "rusr"             => (owner_digit & 4) != 0,
          "xusr"             => (owner_digit & 1) != 0,
          "wgrp"             => (group_digit & 2) != 0,
          "rgrp"             => (group_digit & 4) != 0,
          "xgrp"             => (group_digit & 1) != 0,
          "woth"             => (other_digit & 2) != 0,
          "roth"             => (other_digit & 4) != 0,
          "xoth"             => (other_digit & 1) != 0,
          "isuid"            => (special_digit & 4) != 0,
          "isgid"            => (special_digit & 2) != 0,
          "blocks"           => blocks,
          "disk_usage_bytes" => blocks * 512,
          "block_size"       => block_size,
          "device_type"      => device_type,
        }.transform_values { |v| JSON.parse(v.to_json) }
        if flags_value = flags
          hash["flags"] = JSON::Any.new(flags_value)
        end
        if generation_value = generation
          hash["generation"] = JSON::Any.new(generation_value)
        end
        hash["pw_name"] = JSON::Any.new(pw_name)
        hash["gr_name"] = JSON::Any.new(gr_name)
        hash
      end

      # Matches GNU `stat -c '%a'`: the type bits are stripped and the
      # special (setuid/setgid/sticky) digit is only included when
      # non-zero (e.g. 0o100644 -> "644", 0o104755 -> "4755"). Also used
      # by `file.cr` to compare a freshly-lstat'd mode against a
      # requested numeric `mode:` parameter without shelling to `stat`.
      def self.perm_octal(mode : Int32) : String
        special_digit = (mode >> 9) & 0o7
        owner_digit = (mode >> 6) & 0o7
        group_digit = (mode >> 3) & 0o7
        other_digit = mode & 0o7

        special_digit == 0 ? "#{owner_digit}#{group_digit}#{other_digit}" : "#{special_digit}#{owner_digit}#{group_digit}#{other_digit}"
      end

      def self.regular_file?(mode : Int32) : Bool
        (mode & LibC::S_IFMT) == LibC::S_IFREG
      end

      def self.symlink?(mode : Int32) : Bool
        (mode & LibC::S_IFMT) == LibC::S_IFLNK
      end
    end
  end
end
