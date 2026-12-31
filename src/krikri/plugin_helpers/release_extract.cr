require "bz2"
require "compress/gzip"
require "crystar"
require "file_utils"
require "xz"
require "zip64"

module Krikri
  module PluginHelpers
    # Content-probed archive reading/extraction for krikri.github_release_install
    # (issue #3790). GitHub release assets arrive as tar, tar.gz, tar.xz,
    # tar.bz2 or zip; the tar family is read in-process with naqvis/crystar
    # (compressed with the already-pinned xz/bz2 shards and the stdlib gzip
    # reader) and zip with crystal-garage/crystal-zip64. There is deliberately
    # no filename-extension detection and no `tar`/`unzip` subprocess:
    # attempting to parse the bytes IS the probe. A raw binary misnamed
    # `*.gz` or `*.zip` must never be mistaken for an archive, so a probe
    # only counts when the parse is structurally confirmed, not merely
    # un-raised (see the per-probe gates below).
    #
    # Member security (design doc §4): extract() validates EVERY member
    # before writing anything - absolute paths, any ".." path component and
    # tar symlink/hardlink entries are rejected with UnsafeMemberError
    # naming the offending member. Device/FIFO tar entries are rejected too:
    # the module commonly runs with become: true, and creating device nodes
    # from a release asset is never legitimate. Directory entries are
    # validated like any other member and created on disk, but are NOT
    # included in extract()'s return value (the return lists the extracted
    # FILE members - the candidates a `binary:` selection can match);
    # list_members() is the full listing, directories included, with names
    # exactly as the archive stores them.
    #
    # Zip symlink limitation: a zip "symlink" is a regular entry whose
    # content is the link target plus a unix mode (0o120777) in the central
    # directory's EXTERNAL file attributes. Zip64::Reader builds entries from
    # the LOCAL file header, and even Zip64's central-directory parser reads
    # the external attributes and discards them, so symlink entries are not
    # detectable through this shard. They are still safe to extract: such an
    # entry is written as a regular file containing the link-target text
    # (never as a symlink), and the absolute/".." path checks below are the
    # zip-slip defense either way.
    module ReleaseExtract
      class NotAnArchiveError < Exception
      end

      class UnsafeMemberError < Exception
      end

      # Internal: one probe could not confirm its format. Carried as a
      # message so NotAnArchiveError can report BOTH probes' failure output.
      private class ProbeFailure < Exception
      end

      private enum Compression
        None
        Gzip
        Xz
        Bz2
      end

      private enum Format
        Tar
        Zip
      end

      private enum MemberKind
        File
        Dir
        Metadata
      end

      # One validated member for the collision pass: the normalized name
      # and whether it is a file (a dir entry and a file of the same name
      # cannot both be written; a file may never have members under it).
      private record MemberEntry, name : String, file : Bool

      private record EocdInfo, entries : UInt16

      # Compression-layer magic bytes (content probes, never extensions).
      GZIP_MAGIC = Bytes[0x1f_u8, 0x8b_u8, 0x08_u8]
      XZ_MAGIC   = Bytes[0xfd_u8, 0x37_u8, 0x7a_u8, 0x58_u8, 0x5a_u8, 0x00_u8]
      BZ2_MAGIC  = Bytes[0x42_u8, 0x5a_u8, 0x68_u8] # "BZh"

      # End-of-central-directory record: signature PK\x05\x06 (u32
      # 0x06054b50, stored little-endian), 22 bytes plus an optional
      # comment of up to 65535 bytes.
      EOCD_SIGNATURE   = Bytes[0x50_u8, 0x4b_u8, 0x05_u8, 0x06_u8]
      EOCD_SIZE        =    22
      MAX_ZIP_COMMENT  = 65535
      EOCD_SCAN_WINDOW = EOCD_SIZE + MAX_ZIP_COMMENT

      # A canonical empty tar archive is the two 512-byte zero end-of-archive
      # blocks. Crystar reports "no entries" for those AND for garbage it
      # cannot classify (a short file, or a first block whose header checksum
      # does not verify), so the zero-entry tar probe additionally requires
      # the decompressed stream to actually begin with those 1024 zero bytes.
      EMPTY_TAR_MARKER_SIZE = 1024

      # Member names of the archive, exactly as it stores them (tar family
      # via crystar, zip via Zip64::Reader), content-probed in that order.
      # Directory entries keep their stored trailing slash. Neither probe
      # confirming a format raises NotAnArchiveError with BOTH probes'
      # failure output in the message. Members are NOT validated here -
      # extract() is the enforcement point; this listing feeds the plugin's
      # `binary:` candidate matching, which must also see hostile entries.
      def self.list_members(archive_path : String) : Array(String)
        tar_failure : String?
        begin
          return tar_member_names(archive_path)
        rescue ex
          tar_failure = failure_text(ex)
        end

        zip_failure : String?
        begin
          return zip_member_names(archive_path)
        rescue ex
          zip_failure = failure_text(ex)
        end

        raise NotAnArchiveError.new(not_archive_message(archive_path, tar_failure, zip_failure))
      end

      # Validates ALL members first (UnsafeMemberError naming the offending
      # member), then extracts the whole archive into dest_dir (created if
      # needed), returning the extracted relative member paths - the FILE
      # members, normalized (no "./" prefix, no trailing slash on directory
      # names); directory entries are created on disk but not returned.
      # The two-pass design (validate walk, then write walk) means a hostile
      # archive leaves no partial extraction behind.
      def self.extract(archive_path : String, dest_dir : String) : Array(String)
        format = probe_and_validate(archive_path)

        FileUtils.mkdir_p(dest_dir)
        extracted = [] of String
        case format
        when Format::Tar
          extract_tar(archive_path, dest_dir, extracted)
        when Format::Zip
          extract_zip(archive_path, dest_dir, extracted)
        end
        extracted
      end

      # --- probing ---------------------------------------------------------

      # Determines the format AND validates every member before extract()
      # writes anything. UnsafeMemberError always propagates: a confirmed
      # tar/zip with a hostile member is never re-probed as the other format
      # (that would mask the member error as NotAnArchiveError).
      private def self.probe_and_validate(archive_path : String) : Format
        tar_failure : String?
        begin
          tar_probe_and_validate(archive_path)
          return Format::Tar
        rescue ex : UnsafeMemberError
          raise ex
        rescue ex
          tar_failure = failure_text(ex)
        end

        zip_failure : String?
        begin
          zip_probe_and_validate(archive_path)
          return Format::Zip
        rescue ex : UnsafeMemberError
          raise ex
        rescue ex
          zip_failure = failure_text(ex)
        end

        raise NotAnArchiveError.new(not_archive_message(archive_path, tar_failure, zip_failure))
      end

      # Walks the tar family and collects member names. Raises ProbeFailure
      # when the parse is not structurally confirmed as a tar.
      private def self.tar_member_names(archive_path : String) : Array(String)
        names = [] of String
        each_tar_header(archive_path) do |header|
          # PAX global headers are metadata, not members (see
          # tar_member_kind); they never reach the candidate listing.
          next if header.flag == Crystar::XGLOBAL_HEADER.ord.to_u8
          names << header.name
        end
        if names.empty? && !empty_tar_marker?(archive_path)
          raise ProbeFailure.new(tar_zero_entry_reason(archive_path))
        end
        names
      end

      # Same single walk as the tar probe, plus member validation, for
      # extract()'s validate-first pass.
      private def self.tar_probe_and_validate(archive_path : String) : Nil
        count = 0
        entries = [] of MemberEntry
        each_tar_header(archive_path) do |header|
          count += 1
          kind = tar_member_kind(header)
          next if kind == MemberKind::Metadata
          entries << MemberEntry.new(validate_member_path(header.name), kind == MemberKind::File)
        end
        if count == 0 && !empty_tar_marker?(archive_path)
          raise ProbeFailure.new(tar_zero_entry_reason(archive_path))
        end
        validate_no_collisions(entries)
      end

      # Walks the zip and collects member names. The EOCD signature scan is
      # the structural confirmation: Zip64::Reader#next_entry treats ANY
      # unrecognized signature at the read position as "no more entries",
      # so without the scan a random file would "parse" as an empty zip.
      private def self.zip_member_names(archive_path : String) : Array(String)
        eocd = require_eocd(archive_path)
        names = [] of String
        Zip64::Reader.open(archive_path) do |zip|
          zip.each_entry { |entry| names << entry.filename }
        end
        verify_eocd_entry_count(eocd, names.size)
        names
      end

      # Same single walk as the zip probe, plus member validation, for
      # extract()'s validate-first pass.
      private def self.zip_probe_and_validate(archive_path : String) : Nil
        eocd = require_eocd(archive_path)
        count = 0
        entries = [] of MemberEntry
        Zip64::Reader.open(archive_path) do |zip|
          zip.each_entry do |entry|
            count += 1
            entries << MemberEntry.new(validate_member_path(entry.filename), !entry.dir?)
          end
        end
        verify_eocd_entry_count(eocd, count)
        validate_no_collisions(entries)
      end

      # Cross-checks the entry count the EOCD declares against what the
      # streaming reader actually found, so a stray EOCD-signature match
      # cannot pass for a readable zip. Zip64 archives store 0xffff here
      # (the real count lives in the zip64 EOCD record), so those skip
      # the check.
      private def self.verify_eocd_entry_count(eocd : EocdInfo, found : Int) : Nil
        if eocd.entries != 0xffff_u16 && eocd.entries.to_i != found
          raise ProbeFailure.new(
            "central directory declares #{eocd.entries} entries but " \
            "#{found} were readable")
        end
      end

      private def self.require_eocd(archive_path : String) : EocdInfo
        find_eocd(archive_path) || raise ProbeFailure.new(
          "no end-of-central-directory record (PK\\x05\\x06) in the last " \
          "#{EOCD_SCAN_WINDOW} bytes")
      end

      # Locates the end-of-central-directory record by scanning the tail of
      # the file for its signature, LAST occurrence first (the real record is
      # the last one; a stray PK\x05\x06 inside member data or the comment
      # must not shadow it). Only positions that can still hold the full
      # 22-byte record are considered.
      private def self.find_eocd(archive_path : String) : EocdInfo?
        size = File.size(archive_path)
        return nil if size < EOCD_SIZE

        window = Math.min(size, EOCD_SCAN_WINDOW.to_i64)
        tail = Bytes.new(window.to_i)
        File.open(archive_path) do |file|
          file.seek(size - window)
          file.read_fully(tail)
        end

        index = tail.size - EOCD_SIGNATURE.size
        while index >= 0
          if tail[index, EOCD_SIGNATURE.size] == EOCD_SIGNATURE && index + EOCD_SIZE <= tail.size
            return EocdInfo.new(entries: read_u16_le(tail, index + 10))
          end
          index -= 1
        end
        nil
      end

      # Re-opens the (decompressed) stream and checks whether it begins with
      # the 1024 zero bytes of a canonical empty archive. Only consulted on
      # the zero-entry path, so the extra decompression is rare.
      private def self.empty_tar_marker?(archive_path : String) : Bool
        buffer = Bytes.new(EMPTY_TAR_MARKER_SIZE)
        File.open(archive_path) do |file|
          got = case compression_of(file)
                when Compression::Gzip
                  Compress::Gzip::Reader.open(file) { |gzip_stream| gzip_stream.read_fully?(buffer) }
                when Compression::Xz
                  Compress::XZ::Reader.open(file) { |xz_stream| xz_stream.read_fully?(buffer) }
                when Compression::Bz2
                  Compress::BZ2::Reader.open(file) { |bz2_stream| bz2_stream.read_fully?(buffer) }
                else
                  file.read_fully?(buffer)
                end
          got == EMPTY_TAR_MARKER_SIZE && buffer.all?(&.zero?)
        end
      end

      private def self.tar_zero_entry_reason(archive_path : String) : String
        if File.size(archive_path) == 0
          "file is empty"
        else
          "parsed no entries and the stream does not begin with the " \
          "#{EMPTY_TAR_MARKER_SIZE}-zero-byte end-of-archive marker"
        end
      end

      # Sniffs the compression layer from magic bytes (never extensions) and
      # rewinds, so the caller's reader starts at offset 0 either way.
      private def self.compression_of(file : File) : Compression
        head = Bytes.new(XZ_MAGIC.size)
        got = 0
        while got < head.size
          byte = file.read_byte
          break if byte.nil?
          head[got] = byte
          got += 1
        end
        file.seek(0)
        if got >= XZ_MAGIC.size && head == XZ_MAGIC
          Compression::Xz
        elsif got >= GZIP_MAGIC.size && head[0, GZIP_MAGIC.size] == GZIP_MAGIC
          Compression::Gzip
        elsif got >= BZ2_MAGIC.size && head[0, BZ2_MAGIC.size] == BZ2_MAGIC
          Compression::Bz2
        else
          Compression::None
        end
      end

      # Yields each tar header, transparently decompressing gz/xz/bz2 layers.
      private def self.each_tar_header(archive_path : String, &handler : Crystar::Header ->) : Nil
        File.open(archive_path) do |file|
          case compression_of(file)
          when Compression::Gzip
            Compress::Gzip::Reader.open(file) { |gzip_stream| crystar_each(gzip_stream) { |header| handler.call(header) } }
          when Compression::Xz
            Compress::XZ::Reader.open(file) { |xz_stream| crystar_each(xz_stream) { |header| handler.call(header) } }
          when Compression::Bz2
            Compress::BZ2::Reader.open(file) { |bz2_stream| crystar_each(bz2_stream) { |header| handler.call(header) } }
          else
            crystar_each(file) { |header| handler.call(header) }
          end
        end
      end

      private def self.crystar_each(stream : IO, &handler : Crystar::Header ->) : Nil
        Crystar::Reader.open(stream) do |tar|
          tar.each_entry { |header| handler.call(header) }
        end
      end

      # --- validation ------------------------------------------------------

      # Maps a crystar typeflag to the kinds this module handles. Both
      # 0x00 (the v7/REGA byte Crystar's writer leaves for default
      # headers) and '0' count as regular files; a trailing slash promotes
      # either to a directory, matching the promotion Crystar documents.
      # 'S' (GNU sparse) is a regular file whose logical data crystar reads.
      # 'g' (PAX global header) is Metadata: crystar merges the records
      # into the entries they apply to, and git-archive/bsdtar tars carry
      # one routinely, so it is skipped, never a member. Everything else -
      # symlinks, hard links, device nodes, FIFOs - is rejected: fail
      # closed for an installer that often runs as root.
      private def self.tar_member_kind(header : Crystar::Header) : MemberKind
        case header.flag
        when 0x00_u8, Crystar::REG.ord.to_u8
          header.name.ends_with?('/') ? MemberKind::Dir : MemberKind::File
        when Crystar::DIR.ord.to_u8
          MemberKind::Dir
        when Crystar::GNU_SPARSE.ord.to_u8
          MemberKind::File
        when Crystar::XGLOBAL_HEADER.ord.to_u8
          MemberKind::Metadata
        when Crystar::LINK.ord.to_u8
          raise UnsafeMemberError.new(unsafe_member_text(header.name, "tar hard link entry"))
        when Crystar::SYMLINK.ord.to_u8
          raise UnsafeMemberError.new(unsafe_member_text(header.name, "tar symlink entry"))
        when Crystar::CHAR.ord.to_u8
          raise UnsafeMemberError.new(unsafe_member_text(header.name, "tar character device entry"))
        when Crystar::BLOCK.ord.to_u8
          raise UnsafeMemberError.new(unsafe_member_text(header.name, "tar block device entry"))
        when Crystar::FIFO.ord.to_u8
          raise UnsafeMemberError.new(unsafe_member_text(header.name, "tar FIFO entry"))
        else
          raise UnsafeMemberError.new(unsafe_member_text(header.name,
            "unsupported tar entry type flag 0x#{header.flag.to_s(base: 16, precision: 2, upcase: true)}"))
        end
      end

      # Returns the normalized relative path of a member, or raises
      # UnsafeMemberError naming it. Rejects absolute paths, any ".."
      # component, NUL bytes and names that normalize to nothing. Empty and
      # "." components are collapsed. On Linux a backslash is an ordinary
      # filename character and cannot traverse (File.join splits on '/'
      # only), so it is not rejected.
      private def self.validate_member_path(raw_name : String) : String
        if raw_name.empty?
          raise UnsafeMemberError.new("archive member with an empty name is unsafe")
        end
        if raw_name.includes?('\0')
          raise UnsafeMemberError.new(unsafe_member_text(raw_name, "name contains a NUL byte"))
        end
        if raw_name.starts_with?('/')
          raise UnsafeMemberError.new(unsafe_member_text(raw_name, "absolute path"))
        end

        components = [] of String
        raw_name.split('/').each do |component|
          if component == ".."
            raise UnsafeMemberError.new(unsafe_member_text(raw_name, "'..' path component"))
          elsif component != "" && component != "."
            components << component
          end
        end

        if components.empty?
          raise UnsafeMemberError.new(unsafe_member_text(raw_name, "resolves to an empty path"))
        end
        components.join('/')
      end

      # The canonical normalized form of a member name: empty and "."
      # components collapse, a leading "./" and trailing slashes come off.
      # The plugin's selection and the extraction both compare through this
      # one function, so a stored name like "a/./b" cannot match one shape
      # and extract under the other. Raises UnsafeMemberError for names
      # that are not members at all.
      def self.normalize_member_path(raw_name : String) : String
        validate_member_path(raw_name)
      end

      # A file member whose path is a parent of another member cannot be
      # written: the write pass would hit a raw File::Error (a file in the
      # way of mkdir_p, a directory in the way of File.open) and surface as
      # a module crash on release-asset-controlled input. Fail cleanly
      # instead. Directory entries above files ("docs/" + "docs/readme")
      # are the normal tar shape and never collide; duplicate identical
      # entries are tolerated (the write pass truncates, the last wins).
      private def self.validate_no_collisions(entries : Array(MemberEntry)) : Nil
        entries.each do |entry|
          entries.each do |other|
            next if entry == other
            if entry.name == other.name
              if entry.file != other.file
                raise UnsafeMemberError.new(
                  unsafe_member_text(entry.name, "exists as both a file and a directory"))
              end
            elsif entry.file && other.name.starts_with?("#{entry.name}/")
              raise UnsafeMemberError.new(
                unsafe_member_text(other.name, "member '#{entry.name}' blocks it (file-in-path collision)"))
            end
          end
        end
      end

      # --- extraction ------------------------------------------------------

      # The archive's own modes are deliberately NOT applied: the module's
      # mode/owner/group params govern the installed binary, and carrying
      # setuid/setgid or hostile modes from a release asset into the staging
      # tree would be a privilege-escalation vector. Files are created with
      # default permissions; the caller chmods what it installs.
      private def self.extract_tar(archive_path : String, dest_dir : String, extracted : Array(String)) : Nil
        each_tar_header(archive_path) do |header|
          kind = tar_member_kind(header)
          next if kind == MemberKind::Metadata
          name = validate_member_path(header.name)
          target = File.join(dest_dir, name)
          case kind
          when MemberKind::Dir
            FileUtils.mkdir_p(target)
          when MemberKind::File
            FileUtils.mkdir_p(File.dirname(target))
            File.open(target, "w") { |writer| IO.copy(header.io, writer) }
            extracted << name
          end
        end
      end

      private def self.extract_zip(archive_path : String, dest_dir : String, extracted : Array(String)) : Nil
        Zip64::Reader.open(archive_path) do |zip|
          zip.each_entry do |entry|
            kind = entry.dir? ? MemberKind::Dir : MemberKind::File
            name = validate_member_path(entry.filename)
            target = File.join(dest_dir, name)
            case kind
            when MemberKind::Dir
              FileUtils.mkdir_p(target)
            when MemberKind::File
              FileUtils.mkdir_p(File.dirname(target))
              File.open(target, "w") { |writer| IO.copy(entry.io, writer) }
              extracted << name
            end
          end
        end
      end

      # --- error text -------------------------------------------------------

      private def self.not_archive_message(archive_path : String, tar_failure : String?, zip_failure : String?) : String
        "#{archive_path} is not a tar, tar.gz, tar.xz, tar.bz2 or zip archive " \
        "(tar probe: #{tar_failure}; zip probe: #{zip_failure})"
      end

      private def self.unsafe_member_text(name : String, reason : String) : String
        "archive member #{name.inspect} is unsafe: #{reason}"
      end

      private def self.failure_text(ex : Exception) : String
        message = ex.message
        message.nil? || message.empty? ? ex.class.name : message
      end

      private def self.read_u16_le(bytes : Bytes, offset : Int) : UInt16
        bytes[offset].to_u16 | (bytes[offset + 1].to_u16 << 8)
      end
    end
  end
end
