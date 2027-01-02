# Crystal's stdlib does not bind umask(2); declare it at top level, as
# the crypto plugins do, so single-plugin specs compile too.
lib LibC
  fun umask(mask : ModeT) : ModeT
end

require "../python_repr"
require "./file_attrs"

module Krikri
  module PluginHelpers
    # community.crypto's private module_utils/_io.py write_file(): stage
    # the bytes in the SYSTEM temp dir (tempfile.mkstemp(prefix=b".ansible_tmp")),
    # then hand the file to AnsibleModule.atomic_move, wrapping every
    # exception in "Error while writing result: <e>". The crypto plugins
    # used to stage next to the destination instead, so an unwritable
    # directory surfaced a raw Crystal File error before atomic_move's
    # own writability check could produce real's message (issue #3937).
    module CryptoWriteFile
      class WriteError < Exception
      end

      # basic.py's atomic_move workaround errnos (module_utils/basic.py):
      # cross-device plus the EPERM/EACCES/ETXTBSY/EBUSY ladder.
      FALLBACK_ERRNOS = [
        Errno::EPERM.value, Errno::EXDEV.value, Errno::EACCES.value,
        Errno::ETXTBSY.value, Errno::EBUSY.value,
      ]

      # tempfile.mkstemp(prefix=b".ansible_tmp"): a fresh 0600 file in the
      # system temp dir. Returns its path for the caller to fill before
      # #commit.
      def self.stage : String
        path = File.tempname(".ansible_tmp")
        File.write(path, "", perm: 0o600)
        path
      end

      # Write *content* to *dest* through #stage + #commit. Returns the
      # fail_json message real's write_file produces on failure, nil on
      # success.
      def self.write(dest : String, content : String | Bytes) : String?
        tmp = stage
        begin
          case content
          when String
            File.write(tmp, content)
          when Bytes
            File.write(tmp, content)
          end
        rescue ex
          cleanup(tmp)
          return "Error while writing result into temporary file: #{ex.message}"
        end
        commit(tmp, dest)
      end

      # Move the staged file onto *dest* with atomic_move's semantics and
      # real's write_file error wrapper. Always removes the staged file.
      def self.commit(tmp : String, dest : String) : String?
        target = dest.empty? ? Dir.current : File.expand_path(dest)
        atomic_move(tmp, target)
        nil
      rescue ex
        "Error while writing result: #{ex.message}"
      ensure
        cleanup(tmp)
      end

      def self.cleanup(path : String) : Nil
        File.delete(path) if File.exists?(path)
      rescue File::Error
      end

      private def self.atomic_move(src : String, dest : String) : Nil
        keep_dest_attrs(src, dest)
        creating = !File.exists?(dest)
        begin
          File.rename(src, dest)
        rescue ex : File::Error
          errno = ex.os_error.try(&.value)
          unless errno && FALLBACK_ERRNOS.includes?(errno)
            # write_file hands atomic_move abspath(bytes tmp_name), so
            # Python reprs the source as a bytes literal.
            raise WriteError.new("Could not replace #{PythonRepr.string(dest)} with #{FileAttrs.python_bytes_repr(src)}.")
          end
          fallback_move(src, dest)
        end
        chmod_new_dest(dest) if creating
      end

      private def self.fallback_move(src : String, dest : String) : Nil
        dest_dir = File.dirname(dest)
        begin
          stage_file = File.tempfile(".ansible_tmp", File.basename(dest), dir: dest_dir)
        rescue File::Error
          raise WriteError.new("The destination directory #{PythonRepr.string(dest_dir)} is not writable by the current user.")
        end
        stage = stage_file.path
        begin
          stage_file.close
          copy_with_attrs(src, stage)
          begin
            File.rename(stage, dest)
          rescue File::Error
            raise WriteError.new("Unable to make #{FileAttrs.python_bytes_repr(src)} into to #{PythonRepr.string(dest)}, failed final rename from #{PythonRepr.string(stage)}.")
          end
        rescue ex : WriteError
          raise ex
        rescue File::Error
          raise WriteError.new("Failed to replace #{PythonRepr.string(dest)} with #{FileAttrs.python_bytes_repr(src)}.")
        ensure
          cleanup(stage)
        end
      end

      private def self.copy_with_attrs(src : String, stage : String) : Nil
        src_info = File.info(src, follow_symlinks: false)
        File.open(src, "r") do |in_file|
          File.open(stage, "wb") do |out_file|
            IO.copy(in_file, out_file)
          end
        end
        begin
          File.chown(stage, uid: src_info.owner_id.to_i, gid: src_info.group_id.to_i)
        rescue File::Error
          # basic.py's shutil.move copy is best-effort about ownership.
        end
        File.chmod(stage, lstat_mode_bits(src) || src_info.permissions.value.to_i)
      end

      # basic.py's keep_dest_attrs: copy dest's owner/group and mode onto
      # the staged source before the rename; EPERM from the chown (non-root
      # replacing a foreign-owned dest) is swallowed. os.stat follows a
      # symlink dest, so the target's mode is what gets copied (issue #3968).
      private def self.keep_dest_attrs(src : String, dest : String) : Nil
        return unless File.exists?(dest)
        begin
          dest_info = File.info(dest)
          File.chown(src, uid: dest_info.owner_id.to_i, gid: dest_info.group_id.to_i)
          if bits = stat_mode_bits(dest)
            File.chmod(src, bits)
          end
        rescue ex : File::Error
          raise ex unless ex.os_error.try(&.value) == Errno::EPERM.value
        end
      end

      private def self.chmod_new_dest(dest : String) : Nil
        File.chmod(dest, 0o666 & ~creation_umask)
      end

      private def self.lstat_mode_bits(path : String) : Int32?
        s = uninitialized LibC::Stat
        return nil unless LibC.lstat(path, pointerof(s)) == 0
        s.st_mode.to_i32 & 0o7777
      end

      private def self.stat_mode_bits(path : String) : Int32?
        s = uninitialized LibC::Stat
        return nil unless LibC.stat(path, pointerof(s)) == 0
        s.st_mode.to_i32 & 0o7777
      end

      private def self.creation_umask : Int32
        umask = LibC.umask(0o077)
        LibC.umask(umask)
        umask.to_i32
      end
    end
  end
end
