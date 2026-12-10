module Krikri
  module PluginHelpers
    # Writes the tar bytes Python's tarfile emits in PAX_FORMAT, which is
    # what community.general.archive implicitly asks for: `tarfile.open(dest,
    # "w|gz")`, `"w|bz2"`, `"w|xz"` or `"w"`, with no `format:` argument, so
    # tarfile's DEFAULT_FORMAT (PAX_FORMAT since Python 3.8) applies. Two of
    # tarfile's PAX-only choices are visible in the SIZE of the file the
    # module leaves behind - both as the returned `size:` field and as the
    # bytes a host-state comparison hashes - so they have to be reproduced
    # rather than approximated (issue #2521: a one-file `format: gz,
    # force_archive: true` archive was 189 bytes under Ansible, 106 under
    # krikri):
    #
    # * gettarinfo sets TarInfo.mtime from stat's st_mtime, which is a
    #   FLOAT, and create_pax_header writes any float field at full
    #   precision to a preceding `././@PaxHeader` member - so every member
    #   carries an `mtime=<repr>` pax record. The ustar header itself keeps
    #   the same value rounded to a whole second.
    # * close() pads the archive with NULs up to tarfile.RECORDSIZE (10240),
    #   not merely the two end-of-archive blocks a minimal tar stops at.
    #
    # The remaining rules mirroring create_pax_header: a string field too
    # long for its slot (or not ASCII) moves to a pax record (`path`,
    # `linkpath`, `uname`, `gname`); a number field outside its octal slot
    # (`uid`, `gid`, `size`) becomes 0 in the header plus a pax record.
    module ArchiveTar
      BLOCK_SIZE  = 512
      RECORD_SIZE = BLOCK_SIZE * 20

      LENGTH_NAME  = 100
      LENGTH_LINK  = 100
      LENGTH_UNAME =  32
      LENGTH_GNAME =  32

      # One archive member. `path` is the file to read content from for a
      # regular file and is ignored for any other typeflag.
      record Member,
        name : String,
        path : String,
        mode : Int64,
        uid : Int64,
        gid : Int64,
        size : Int64,
        mtime : Time,
        typeflag : Char = '0',
        link_name : String = "",
        uname : String = "",
        gname : String = ""

      def self.write(io : IO, members : Array(Member)) : Nil
        written = 0_i64

        members.each do |member|
          records = pax_records(member)
          unless records.empty?
            block = pax_block(records)
            io.write(block)
            written += block.size
          end

          header = ustar_header(member)
          io.write(header)
          written += header.size

          written += write_content(io, member) if member.typeflag == '0' && member.size > 0
        end

        io.write(Bytes.new(BLOCK_SIZE * 2, 0_u8))
        written += BLOCK_SIZE * 2

        remainder = written % RECORD_SIZE
        io.write(Bytes.new(RECORD_SIZE - remainder, 0_u8)) if remainder > 0
      end

      # The source file is copied byte for byte and then padded to the next
      # block boundary, like tarfile's addfile does with its copyfileobj.
      private def self.write_content(io : IO, member : Member) : Int64
        written = 0_i64
        buffer = Bytes.new(65536)

        File.open(member.path) do |source|
          while (read = source.read(buffer)) > 0
            io.write(buffer[0, read])
            written += read
          end
        end

        remainder = written % BLOCK_SIZE
        if remainder > 0
          io.write(Bytes.new(BLOCK_SIZE - remainder, 0_u8))
          written += BLOCK_SIZE - remainder
        end

        written
      end

      private def self.pax_records(member : Member) : String
        values = [] of Tuple(String, String)
        values << {"path", member.name} if pax_string?(member.name, LENGTH_NAME)
        values << {"linkpath", member.link_name} if pax_string?(member.link_name, LENGTH_LINK)
        values << {"uname", member.uname} if pax_string?(member.uname, LENGTH_UNAME)
        values << {"gname", member.gname} if pax_string?(member.gname, LENGTH_GNAME)
        values << {"uid", member.uid.to_s} unless fits_octal?(member.uid, 8)
        values << {"gid", member.gid.to_s} unless fits_octal?(member.gid, 8)
        values << {"size", member.size.to_s} unless fits_octal?(member.size, 12)
        # st_mtime is always a float, so tarfile always takes this branch
        # and records the sub-second part the ustar header cannot hold.
        values << {"mtime", member.mtime.to_unix_f.to_s}

        String.build do |io|
          values.each { |(key, value)| write_pax_record(io, key, value) }
        end
      end

      # "<record length> <key>=<value>\n", where the length prefixes the
      # whole record including its own digits - tarfile's own length loop.
      private def self.write_pax_record(io : IO, key : String, value : String) : Nil
        # " <key>=<value>\n": tarfile counts the space after the length
        # prefix in the record, the digits of which are inside the length.
        body = key.bytesize + value.bytesize + 3
        length = 0
        loop do
          candidate = body + length.to_s.bytesize
          break if candidate == length
          length = candidate
        end
        io << length << ' ' << key << '=' << value << '\n'
      end

      private def self.pax_string?(value : String, length : Int32) : Bool
        !value.ascii_only? || value.bytesize > length
      end

      private def self.fits_octal?(value : Int64, digits : Int32) : Bool
        0 <= value < 8_i64 ** (digits - 1)
      end

      private def self.pax_block(records : String) : Bytes
        io = IO::Memory.new
        io.write(header("././@PaxHeader", 0, 0, 0, records.bytesize.to_i64, 0, 'x', "", "", ""))
        io.write(records.to_slice)
        padding = records.bytesize % BLOCK_SIZE
        io.write(Bytes.new(BLOCK_SIZE - padding, 0_u8)) unless padding == 0
        io.to_slice
      end

      # A field that does not fit its octal slot is written as 0 here and
      # carried by the pax record instead (create_pax_header's overflow
      # branch); the size only matters for a regular file, which is the one
      # type whose content follows the header.
      private def self.ustar_header(member : Member) : Bytes
        uid = fits_octal?(member.uid, 8) ? member.uid : 0_i64
        gid = fits_octal?(member.gid, 8) ? member.gid : 0_i64
        size = fits_octal?(member.size, 12) ? member.size : 0_i64
        seconds = member.mtime.to_unix_f.round.to_i64
        mtime = fits_octal?(seconds, 12) ? seconds : 0_i64

        header(member.name, member.mode, uid, gid, size, mtime,
          member.typeflag, member.link_name, member.uname, member.gname)
      end

      private def self.header(name : String, mode : Int64, uid : Int64, gid : Int64,
                              size : Int64, mtime : Int64, typeflag : Char,
                              link_name : String, uname : String, gname : String) : Bytes
        block = Bytes.new(BLOCK_SIZE, 0_u8)
        put_text(block, 0, name, LENGTH_NAME)
        put_octal(block, 100, mode & 0o7777, 8)
        put_octal(block, 108, uid, 8)
        put_octal(block, 116, gid, 8)
        put_octal(block, 124, size, 12)
        put_octal(block, 136, mtime, 12)
        put_text(block, 148, "        ", 8)
        block[156] = typeflag.ord.to_u8
        put_text(block, 157, link_name, LENGTH_LINK)
        put_text(block, 257, "ustar\u{0}00", 8)
        put_text(block, 265, uname, LENGTH_UNAME)
        put_text(block, 297, gname, LENGTH_GNAME)

        checksum = block.sum(&.to_i)
        put_text(block, 148, ("%06o" % checksum) + "\u{0} ", 8)
        block
      end

      # tarfile's stn(): bytes truncated to the field, NUL-filled past it,
      # with non-ASCII characters replaced by "?" (it encodes the value as
      # ASCII with errors="replace").
      private def self.put_text(block : Bytes, offset : Int32, value : String, length : Int32) : Nil
        index = 0
        value.each_char do |char|
          break if index >= length
          block[offset + index] = char.ascii? ? char.ord.to_u8 : '?'.ord.to_u8
          index += 1
        end
      end

      # tarfile's itn(): octal digits, zero-padded to the field, then NUL.
      private def self.put_octal(block : Bytes, offset : Int32, value : Int64, digits : Int32) : Nil
        put_text(block, offset, value.to_s(base: 8).rjust(digits - 1, '0'), digits - 1)
        block[offset + digits - 1] = 0_u8
      end
    end
  end
end
