require "../minitest_helper"
require "compress/gzip"
require "../../src/krikri/plugin_helpers/archive_gzip"
require "../../src/krikri/plugin_helpers/archive_tar"

# Pins the tar and gzip framing plugins/archive.cr writes to Python's own
# (issue #2521). community.general.archive hands its tar to Python's
# tarfile, whose PAX_FORMAT output puts every member's full-precision mtime
# in a `././@PaxHeader` record and pads the archive to RECORDSIZE (10240),
# and hands a gz archive to gzip.GzipFile, whose header names the
# destination in its FNAME field. Both change the SIZE of the file the
# module leaves behind - a result field (`size:`) and the bytes a
# host-state comparison hashes - so approximating them reported a 106-byte
# archive where Ansible wrote 189.
private def pax_tar_member(name : String, path : String) : Krikri::PluginHelpers::ArchiveTar::Member
  info = File.info(path, follow_symlinks: false)
  Krikri::PluginHelpers::ArchiveTar::Member.new(
    name: name,
    path: path,
    mode: info.permissions.value.to_i64,
    uid: info.owner_id.to_i64,
    gid: info.group_id.to_i64,
    size: info.size,
    mtime: info.modification_time,
  )
end

describe "archive python framing" do
  it "writes a PAX member and pads the tar to tarfile's RECORDSIZE" do
    work = PluginSpecHelper.tmp_path("archive-pax-tar")
    Dir.mkdir_p(work)
    source = File.join(work, "a.txt")
    File.write(source, "tree a\n")
    mtime = File.info(source).modification_time

    io = IO::Memory.new
    Krikri::PluginHelpers::ArchiveTar.write(io, [pax_tar_member("a.txt", source)])
    tar = io.to_slice

    tar.size.must_equal(10240)

    String.new(tar[0, 14]).must_equal("././@PaxHeader")
    tar[156].must_equal('x'.ord.to_u8)

    # The record's own length prefix counts its own digits, so read the
    # pax header's size field rather than assuming a fraction's digit count.
    payload_size = String.new(tar[124, 11]).to_i(base: 8)
    record = String.new(tar[512, payload_size])
    record.ends_with?("\n").must_equal(true)
    length, value = record.split(' ', 2)
    length.to_i.must_equal(record.bytesize)
    value.chomp.must_equal("mtime=#{mtime.to_unix_f}")

    String.new(tar[1024, 5]).must_equal("a.txt")
    tar[1024 + 156].must_equal('0'.ord.to_u8)
    String.new(tar[1024 + 136, 11]).must_equal(mtime.to_unix_f.round.to_i64.to_s(base: 8).rjust(11, '0'))
    String.new(tar[1536, 7]).must_equal("tree a\n")
  end

  it "writes Python's gzip header, FNAME included" do
    io = IO::Memory.new
    gzip = Krikri::PluginHelpers::ArchiveGzip.new(io, "pack.gz")
    gzip.write("payload".to_slice)
    gzip.close
    data = io.to_slice

    data[0, 3].to_a.must_equal([0x1f, 0x8b, 0x08])
    data[3].must_equal(0x08_u8)
    data[8].must_equal(0x02_u8)
    data[9].must_equal(0xff_u8)
    String.new(data[10, 4]).must_equal("pack")
    data[14].must_equal(0_u8)
    IO::ByteFormat::LittleEndian.decode(UInt32, data[data.size - 4, 4]).must_equal(7_u32)

    Compress::Gzip::Reader.open(IO::Memory.new(data)) { |reader| reader.gets_to_end.must_equal("payload") }
  end

  it "leaves a force_archive gz dest framed like the module real runs" do
    work = PluginSpecHelper.tmp_path("archive-pax-plugin")
    Dir.mkdir_p(File.join(work, "tree"))
    source = File.join(work, "tree", "a.txt")
    File.write(source, "tree a\n")
    dest = File.join(work, "dest-0400.txt")

    result = PluginSpecHelper.run("archive", {
      "path"          => source,
      "dest"          => dest,
      "format"        => "gz",
      "force_archive" => "true",
    })
    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    result["size"].as_i.must_equal(File.size(dest))

    compressed = File.read(dest).to_slice
    compressed[3].must_equal(0x08_u8)
    String.new(compressed[10, 13]).must_equal("dest-0400.txt")
    Compress::Gzip::Reader.open(IO::Memory.new(compressed)) do |reader|
      reader.gets_to_end.bytesize.must_equal(10240)
    end
  end
end
