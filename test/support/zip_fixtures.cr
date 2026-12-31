require "zip64"

# Builds .zip fixtures in-process with Zip64::Writer, replacing the Info-ZIP
# `zip` CLI shell-outs the unarchive specs used to build them with. Every
# member gets an explicit DOS wall clock (the member Time's own zone fields)
# plus a UT (0x5455) extra field carrying the same instant's epoch, so
# `unzip`'s extracted mtime and `zipinfo -T -s`'s timestamp round-trip to one
# epoch on any host zone and the archive bytes are machine-independent.
#
# Symlink members need a small central-directory patch afterwards:
# Zip64::Writer hard-codes 0644 file external attrs and has no symlink entry
# API, so the external-attr field of symlink records is rewritten to
# (S_IFLNK | 0777) << 16, what `zip -y` records. Entries are DEFLATED (the
# writer's block form pairs every entry with a data descriptor; #3790 saw
# its own reader miss STORED entries' descriptors).
module ZipFixtures
  # (S_IFLNK | 0777) << 16, little-endian on disk.
  SYMLINK_EXTERNAL_ATTRS = 0o120777_u32 << 16

  EOCD_SIGNATURE = 0x06054b50_u32
  CD_SIGNATURE   = 0x02014b50_u32
  CD_HEADER_SIZE =             46
  # external file attributes sit at byte 38 of a central-directory record
  CD_EXT_ATTR_OFFSET = 38

  struct Member
    getter name : String
    getter content : Bytes
    getter time : Time
    getter symlink_target : String?

    def initialize(@name : String, @content : Bytes, @time : Time, @symlink_target : String? = nil)
    end
  end

  def self.file(name : String, content : String, time : Time) : Member
    Member.new(name, content.to_slice, time)
  end

  def self.dir(name : String, time : Time) : Member
    dir_name = name.ends_with?('/') ? name : name + '/'
    Member.new(dir_name, Bytes.empty, time)
  end

  # A symlink member the way `zip -y` stores one: the entry's content is the
  # link target path.
  def self.symlink(name : String, target : String, time : Time) : Member
    Member.new(name, target.to_slice, time, target)
  end

  def self.build(path : String, members : Array(Member)) : Nil
    File.open(path, "w") do |file|
      Zip64::Writer.open(file, sync_close: false) do |zip|
        members.each do |member|
          entry = Zip64::Writer::Entry.new(member.name, member.time, "", ut_extra(member.time))
          # io.write, not `<<`: IO#<<'s only overload is the generic
          # `obj.to_s io` one, and Slice#to_s writes the inspect form.
          zip.add(entry) { |io| io.write(member.content) }
        end
      end
    end
    patch_symlink_external_attrs(path, members)
  end

  # UT (0x5455) extended timestamp: flags byte 0x01 = modification time
  # present, then the epoch as four little-endian bytes.
  private def self.ut_extra(time : Time) : Bytes
    epoch = time.to_unix
    Bytes[0x55, 0x54, 0x05, 0x00, 0x01,
      epoch.to_u32!.to_u8!, ((epoch >> 8) & 0xff_u64).to_u8!,
      ((epoch >> 16) & 0xff_u64).to_u8!, ((epoch >> 24) & 0xff_u64).to_u8!]
  end

  private def self.patch_symlink_external_attrs(path : String, members : Array(Member)) : Nil
    symlink_names = Set(String).new
    members.each { |member| symlink_names << member.name if member.symlink_target }
    return if symlink_names.empty?

    File.open(path, "r+") do |file|
      eocd_offset = find_eocd_offset(file)
      return unless eocd_offset

      file.seek(eocd_offset + 16, IO::Seek::Set)
      cd_offset = file.read_bytes(UInt32, IO::ByteFormat::LittleEndian).to_i64
      patch_central_directory(file, cd_offset, symlink_names)
    end
  end

  private def self.find_eocd_offset(file : File) : Int64?
    size = file.size
    scan_from = Math.max(0_i64, size - 65_557_i64)
    offset = size - 22_i64
    signature = Bytes.new(4)
    while offset >= scan_from
      file.seek(offset, IO::Seek::Set)
      file.read_fully(signature)
      return offset if read_u32_le(signature, 0) == EOCD_SIGNATURE
      offset -= 1
    end
    nil
  end

  private def self.patch_central_directory(file : File, cd_offset : Int64, symlink_names : Set(String)) : Nil
    record_offset = cd_offset
    header = Bytes.new(CD_HEADER_SIZE)
    while true
      file.seek(record_offset, IO::Seek::Set)
      file.read_fully(header[0, 4])
      break unless read_u32_le(header, 0) == CD_SIGNATURE
      file.read_fully(header[4, CD_HEADER_SIZE - 4])

      name_length = read_u16_le(header, 28)
      extra_length = read_u16_le(header, 30)
      comment_length = read_u16_le(header, 32)
      name = Bytes.new(name_length)
      file.read_fully(name)
      if symlink_names.includes?(String.new(name))
        write_u32_le(header, CD_EXT_ATTR_OFFSET, SYMLINK_EXTERNAL_ATTRS)
        file.seek(record_offset, IO::Seek::Set)
        file.write(header)
      end
      record_offset += CD_HEADER_SIZE + name_length + extra_length + comment_length
    end
  end

  private def self.read_u16_le(bytes : Bytes, offset : Int) : UInt16
    bytes[offset].to_u16 | (bytes[offset + 1].to_u16 << 8)
  end

  private def self.read_u32_le(bytes : Bytes, offset : Int) : UInt32
    read_u16_le(bytes, offset).to_u32 | (read_u16_le(bytes, offset + 2).to_u32 << 16)
  end

  private def self.write_u32_le(bytes : Bytes, offset : Int, value : UInt32) : Nil
    4.times do |i|
      bytes[offset + i] = ((value >> (8 * i)) & 0xff_u32).to_u8!
    end
  end
end
