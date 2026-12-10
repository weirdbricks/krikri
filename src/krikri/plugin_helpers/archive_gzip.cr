require "compress/deflate"
require "compress/gzip"
require "digest/crc32"

module Krikri
  module PluginHelpers
    # The gzip stream Python's gzip module writes, which is what
    # community.general.archive produces for gz - through
    # `gzip.open(dest, "wb")` for a single-file compression and through
    # `tarfile.open(dest, "w|gz")` (a GzipFile over the tar) for an archive.
    # Crystal's Compress::Gzip::Writer writes the same deflate stream and
    # trailer but a shorter header, and the header length is most of the
    # size difference a caller can see (`size:` in the result, and the bytes
    # of the file itself) - issue #2521: a 10240-byte PAX tar of one small
    # file gzips to 197 bytes with Python's header and 187 with a bare one.
    #
    # gzip.GzipFile's own header, reproduced field for field:
    # * FNAME, holding the destination's basename with a trailing ".gz"
    #   stripped (Python encodes it as Latin-1, falling back to no name at
    #   all for a name it cannot represent - mirrored by skipping the field
    #   for a non-ASCII basename).
    # * MTIME from the wall clock, which gzip needs and both engines rewrite
    #   on every run, so it can never match across runs - only the field's
    #   presence and width matter here.
    # * XFL 2 (RFC 1952's "maximum compression" marker) because both call
    #   sites use Python's default level 9.
    # * OS 255, "unknown".
    class ArchiveGzip < IO
      def initialize(@io : IO, dest_basename : String)
        @deflate = Compress::Deflate::Writer.new(@io, level: Compress::Gzip::BEST_COMPRESSION)
        @crc32 = ::Digest::CRC32.initial
        @isize = 0_u32
        @closed = false
        write_header(dest_basename)
      end

      def read(slice : Bytes) : NoReturn
        raise IO::Error.new("Can't read from ArchiveGzip")
      end

      def write(slice : Bytes) : Nil
        return if slice.empty?

        @deflate.write(slice)
        @crc32 = ::Digest::CRC32.update(slice, @crc32)
        @isize &+= slice.size
      end

      def close : Nil
        return if @closed
        @closed = true

        @deflate.close
        @io.write_bytes(@crc32, IO::ByteFormat::LittleEndian)
        @io.write_bytes(@isize, IO::ByteFormat::LittleEndian)
      end

      def closed? : Bool
        @closed
      end

      private def write_header(dest_basename : String) : Nil
        name = dest_basename.ends_with?(".gz") ? dest_basename[0..-4] : dest_basename
        name = "" unless name.ascii_only?

        @io.write_byte(0x1f_u8)
        @io.write_byte(0x8b_u8)
        @io.write_byte(0x08_u8)
        @io.write_byte(name.empty? ? 0x00_u8 : 0x08_u8)
        @io.write_bytes(Time.utc.to_unix.to_u32, IO::ByteFormat::LittleEndian)
        @io.write_byte(0x02_u8)
        @io.write_byte(0xff_u8)
        unless name.empty?
          @io.write(name.to_slice)
          @io.write_byte(0x00_u8)
        end
      end
    end
  end
end
