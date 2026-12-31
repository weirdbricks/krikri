require "../minitest_helper"
require "bz2"
require "compress/gzip"
require "compress/zip"
require "crystar"
require "digest/crc32"
require "file_utils"
require "xz"
require "zip64"
require "../../src/krikri/plugin_helpers/release_extract"

# Fixtures for the content-probed extraction helper (issue #3790). Everything
# is built Crystal-side - crystar's writer for the tar family (including the
# hostile symlink/hardlink/".."/absolute entries, which its Header typeflags
# express directly), the stdlib gzip/xz/bz2 writers (the same composition
# plugins/archive.cr uses) for the compressed tar family, Zip64::Writer for
# the DEFLATED zip and the stdlib Compress::Zip::Writer for the STORED zip
# (Zip64's own writer pairs STORED with a data descriptor whose sizes its
# reader cannot see - IO::Sized(0) - so the stdlib, which writes STORED sizes
# in the local header like Info-ZIP and non-streaming Python, is the faithful
# fixture). No subprocesses, no system tar.

private def tar_header(name : String, content : String = "", flag : Char = '0',
                       link_name : String = "", mode : Int64 = 0o644_i64) : Crystar::Header
  Crystar::Header.new(
    name: name,
    flag: flag.ord.to_u8,
    size: content.bytesize.to_i64,
    mode: mode,
    link_name: link_name,
  )
end

private def tar_add_file(tar : Crystar::Writer, name : String, content : String, mode : Int64 = 0o644_i64) : Nil
  tar.write_header(tar_header(name, content, mode: mode))
  tar.write(content.to_slice)
end

private def build_tar(path : String, & : Crystar::Writer ->) : Nil
  FileUtils.mkdir_p(File.dirname(path))
  File.open(path, "w") do |file|
    Crystar::Writer.open(file, sync_close: false) { |tar| yield tar }
  end
end

private def compress_tar(tar_path : String, dest_path : String, format : String) : Nil
  FileUtils.mkdir_p(File.dirname(dest_path))
  File.open(dest_path, "w") do |file|
    case format
    when "gz"
      Compress::Gzip::Writer.open(file, sync_close: false) { |gzip_stream| File.open(tar_path) { |source| IO.copy(source, gzip_stream) } }
    when "xz"
      Compress::XZ::Writer.open(file, sync_close: false) { |xz_stream| File.open(tar_path) { |source| IO.copy(source, xz_stream) } }
    when "bz2"
      Compress::BZ2::Writer.open(file, sync_close: false) { |bz2_stream| File.open(tar_path) { |source| IO.copy(source, bz2_stream) } }
    else
      raise "unknown compression format #{format}"
    end
  end
end

private def build_zip(path : String, & : Zip64::Writer ->) : Nil
  FileUtils.mkdir_p(File.dirname(path))
  File.open(path, "w") do |file|
    Zip64::Writer.open(file, sync_close: false) { |zip| yield zip }
  end
end

# The first local file header (PK\x03\x04) of a zip: enough to assert the
# entry's compression-method field (bytes 8..9) and prove what the fixture
# really is.
private def first_local_file_header(path : String) : Bytes
  header = Bytes.new(30)
  File.open(path) do |file|
    file.read_fully(header)
  end
  header
end

describe Krikri::PluginHelpers::ReleaseExtract do
  it "lists the members of a plain tar in archive order, directories with their trailing slash" do
    tar_path = PluginSpecHelper.tmp_path("list-plain", "plain.tar")
    build_tar(tar_path) do |tar|
      tar.write_header(tar_header("docs/", flag: '5', mode: 0o755_i64))
      tar_add_file(tar, "docs/readme.txt", "readme contents\n")
      tar_add_file(tar, "top.txt", "top\n")
    end

    Krikri::PluginHelpers::ReleaseExtract.list_members(tar_path)
      .must_equal(["docs/", "docs/readme.txt", "top.txt"])
  end

  it "extracts a plain tar end-to-end, returning file members and creating directories" do
    tar_path = PluginSpecHelper.tmp_path("extract-plain", "plain.tar")
    build_tar(tar_path) do |tar|
      tar.write_header(tar_header("docs/", flag: '5', mode: 0o755_i64))
      tar_add_file(tar, "docs/readme.txt", "readme contents\n")
      tar_add_file(tar, "top.txt", "top\n")
    end
    dest = PluginSpecHelper.tmp_path("extract-plain", "dest")

    extracted = Krikri::PluginHelpers::ReleaseExtract.extract(tar_path, dest)

    # Directory entries are created but not returned; file members come back
    # normalized, in archive order.
    extracted.must_equal(["docs/readme.txt", "top.txt"])
    File.read(File.join(dest, "docs/readme.txt")).must_equal("readme contents\n")
    File.read(File.join(dest, "top.txt")).must_equal("top\n")
    Dir.exists?(File.join(dest, "docs")).must_equal(true)
  end

  it "extracts the gh release shape (nested member archive)" do
    plain = PluginSpecHelper.tmp_path("gh-shape", "gh.tar")
    tar_path = PluginSpecHelper.tmp_path("gh-shape", "gh_2.40.0_linux_amd64.tar.gz")
    content = "\x7fELF-ish gh binary placeholder\n"
    build_tar(plain) do |tar|
      tar.write_header(tar_header("gh_2.40.0_linux_amd64/", flag: '5', mode: 0o755_i64))
      tar.write_header(tar_header("gh_2.40.0_linux_amd64/bin/", flag: '5', mode: 0o755_i64))
      tar_add_file(tar, "gh_2.40.0_linux_amd64/bin/gh", content, mode: 0o755_i64)
      tar_add_file(tar, "gh_2.40.0_linux_amd64/LICENSE", "MIT\n")
    end
    compress_tar(plain, tar_path, "gz")
    dest = PluginSpecHelper.tmp_path("gh-shape", "dest")

    Krikri::PluginHelpers::ReleaseExtract.list_members(tar_path).must_equal([
      "gh_2.40.0_linux_amd64/",
      "gh_2.40.0_linux_amd64/bin/",
      "gh_2.40.0_linux_amd64/bin/gh",
      "gh_2.40.0_linux_amd64/LICENSE",
    ])

    extracted = Krikri::PluginHelpers::ReleaseExtract.extract(tar_path, dest)
    extracted.must_equal(["gh_2.40.0_linux_amd64/bin/gh", "gh_2.40.0_linux_amd64/LICENSE"])
    File.read(File.join(dest, "gh_2.40.0_linux_amd64/bin/gh")).must_equal(content)
  end

  it "extracts a tar.gz end-to-end" do
    plain = PluginSpecHelper.tmp_path("targz", "asset.tar")
    tar_path = PluginSpecHelper.tmp_path("targz", "asset.tar.gz")
    build_tar(plain) { |tar| tar_add_file(tar, "payload.txt", "gzipped payload\n") }
    compress_tar(plain, tar_path, "gz")
    dest = PluginSpecHelper.tmp_path("targz", "dest")

    Krikri::PluginHelpers::ReleaseExtract.list_members(tar_path).must_equal(["payload.txt"])
    Krikri::PluginHelpers::ReleaseExtract.extract(tar_path, dest).must_equal(["payload.txt"])
    File.read(File.join(dest, "payload.txt")).must_equal("gzipped payload\n")
  end

  it "extracts a tar.xz end-to-end" do
    plain = PluginSpecHelper.tmp_path("tarxz", "asset.tar")
    tar_path = PluginSpecHelper.tmp_path("tarxz", "asset.tar.xz")
    build_tar(plain) { |tar| tar_add_file(tar, "payload.txt", "xzed payload\n") }
    compress_tar(plain, tar_path, "xz")
    dest = PluginSpecHelper.tmp_path("tarxz", "dest")

    Krikri::PluginHelpers::ReleaseExtract.extract(tar_path, dest).must_equal(["payload.txt"])
    File.read(File.join(dest, "payload.txt")).must_equal("xzed payload\n")
  end

  it "extracts a tar.bz2 end-to-end" do
    plain = PluginSpecHelper.tmp_path("tarbz2", "asset.tar")
    tar_path = PluginSpecHelper.tmp_path("tarbz2", "asset.tar.bz2")
    build_tar(plain) { |tar| tar_add_file(tar, "payload.txt", "bzipped payload\n") }
    compress_tar(plain, tar_path, "bz2")
    dest = PluginSpecHelper.tmp_path("tarbz2", "dest")

    Krikri::PluginHelpers::ReleaseExtract.extract(tar_path, dest).must_equal(["payload.txt"])
    File.read(File.join(dest, "payload.txt")).must_equal("bzipped payload\n")
  end

  it "rejects a tar symlink entry with UnsafeMemberError, while still listing it" do
    tar_path = PluginSpecHelper.tmp_path("tar-symlink", "symlink.tar")
    build_tar(tar_path) do |tar|
      tar.write_header(tar_header("evil_link", "", flag: '2', link_name: "/etc/passwd", mode: 0o777_i64))
      tar_add_file(tar, "ok.txt", "fine\n")
    end
    dest = PluginSpecHelper.tmp_path("tar-symlink", "dest")

    # list_members is the raw listing (candidate matching must see hostile
    # entries); extract is the enforcement point.
    Krikri::PluginHelpers::ReleaseExtract.list_members(tar_path).must_equal(["evil_link", "ok.txt"])

    assert_raises_message(Krikri::PluginHelpers::ReleaseExtract::UnsafeMemberError, /evil_link.*symlink/) do
      Krikri::PluginHelpers::ReleaseExtract.extract(tar_path, dest)
    end
    # Validate-first: nothing was written, dest was not even created.
    Dir.exists?(dest).must_equal(false)
  end

  it "rejects a tar hard link entry with UnsafeMemberError" do
    tar_path = PluginSpecHelper.tmp_path("tar-hardlink", "hardlink.tar")
    build_tar(tar_path) do |tar|
      tar_add_file(tar, "original.txt", "original\n")
      tar.write_header(tar_header("copy.txt", "", flag: '1', link_name: "original.txt"))
    end
    dest = PluginSpecHelper.tmp_path("tar-hardlink", "dest")

    assert_raises_message(Krikri::PluginHelpers::ReleaseExtract::UnsafeMemberError, /copy\.txt.*hard link/) do
      Krikri::PluginHelpers::ReleaseExtract.extract(tar_path, dest)
    end
  end

  it "rejects a tar member with a .. component with UnsafeMemberError" do
    tar_path = PluginSpecHelper.tmp_path("tar-dotdot", "dotdot.tar")
    build_tar(tar_path) { |tar| tar_add_file(tar, "../evil", "escaped\n") }
    dest = PluginSpecHelper.tmp_path("tar-dotdot", "dest")

    assert_raises_message(Krikri::PluginHelpers::ReleaseExtract::UnsafeMemberError, /\.\./) do
      Krikri::PluginHelpers::ReleaseExtract.extract(tar_path, dest)
    end
    Dir.exists?(dest).must_equal(false)
  end

  it "rejects a tar member with an absolute path with UnsafeMemberError" do
    tar_path = PluginSpecHelper.tmp_path("tar-absolute", "absolute.tar")
    build_tar(tar_path) { |tar| tar_add_file(tar, "/etc/evil", "escaped\n") }
    dest = PluginSpecHelper.tmp_path("tar-absolute", "dest")

    assert_raises_message(Krikri::PluginHelpers::ReleaseExtract::UnsafeMemberError, /absolute path/) do
      Krikri::PluginHelpers::ReleaseExtract.extract(tar_path, dest)
    end
  end

  it "rejects a zip member with a .. component with UnsafeMemberError" do
    zip_path = PluginSpecHelper.tmp_path("zip-dotdot", "dotdot.zip")
    build_zip(zip_path) { |zip| zip.add("../evil") { |io| io << "escaped" } }
    dest = PluginSpecHelper.tmp_path("zip-dotdot", "dest")

    assert_raises_message(Krikri::PluginHelpers::ReleaseExtract::UnsafeMemberError, /\.\./) do
      Krikri::PluginHelpers::ReleaseExtract.extract(zip_path, dest)
    end
  end

  it "rejects a zip member with an absolute path with UnsafeMemberError" do
    zip_path = PluginSpecHelper.tmp_path("zip-absolute", "absolute.zip")
    build_zip(zip_path) { |zip| zip.add("/etc/evil") { |io| io << "escaped" } }
    dest = PluginSpecHelper.tmp_path("zip-absolute", "dest")

    assert_raises_message(Krikri::PluginHelpers::ReleaseExtract::UnsafeMemberError, /absolute path/) do
      Krikri::PluginHelpers::ReleaseExtract.extract(zip_path, dest)
    end
  end

  it "extracts a DEFLATED zip end-to-end" do
    zip_path = PluginSpecHelper.tmp_path("zip-deflate", "asset.zip")
    build_zip(zip_path) do |zip|
      zip.add_dir("pkg")
      zip.add("pkg/hello.txt") { |io| io << "hello deflate" }
    end
    dest = PluginSpecHelper.tmp_path("zip-deflate", "dest")

    # The fixture really is DEFLATED (method 8 in the local file header).
    header = first_local_file_header(zip_path)
    header[0, 4].must_equal(Bytes[0x50, 0x4b, 0x03, 0x04])
    header[8, 2].must_equal(Bytes[8, 0])

    Krikri::PluginHelpers::ReleaseExtract.list_members(zip_path).must_equal(["pkg/", "pkg/hello.txt"])
    extracted = Krikri::PluginHelpers::ReleaseExtract.extract(zip_path, dest)
    extracted.must_equal(["pkg/hello.txt"])
    File.read(File.join(dest, "pkg/hello.txt")).must_equal("hello deflate")
    Dir.exists?(File.join(dest, "pkg")).must_equal(true)
  end

  it "extracts a STORED zip end-to-end" do
    zip_path = PluginSpecHelper.tmp_path("zip-stored", "stored.zip")
    data = "stored content"
    FileUtils.mkdir_p(File.dirname(zip_path))
    File.open(zip_path, "w") do |file|
      Compress::Zip::Writer.open(file, sync_close: false) do |zip|
        entry = Compress::Zip::Writer::Entry.new("stored.txt")
        entry.compression_method = Compress::Zip::CompressionMethod::STORED
        entry.crc32 = Digest::CRC32.checksum(data)
        entry.uncompressed_size = data.bytesize.to_u32
        entry.compressed_size = data.bytesize.to_u32
        zip.add(entry) { |io| io << data }
      end
    end
    dest = PluginSpecHelper.tmp_path("zip-stored", "dest")

    # The fixture really is STORED (method 0), with the content verbatim.
    header = first_local_file_header(zip_path)
    header[0, 4].must_equal(Bytes[0x50, 0x4b, 0x03, 0x04])
    header[8, 2].must_equal(Bytes[0, 0])
    File.open(zip_path) { |zip_file| zip_file.gets_to_end.includes?(data) }.must_equal(true)

    Krikri::PluginHelpers::ReleaseExtract.list_members(zip_path).must_equal(["stored.txt"])
    Krikri::PluginHelpers::ReleaseExtract.extract(zip_path, dest).must_equal(["stored.txt"])
    File.read(File.join(dest, "stored.txt")).must_equal(data)
  end

  it "raises NotAnArchiveError for a raw binary misnamed .gz, reporting both probes" do
    path = PluginSpecHelper.tmp_path("misnamed-gz", "gh_2.40.0_linux_amd64.gz")
    rnd = Random.new(3790)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, Bytes.new(4096) { rnd.rand(256).to_u8 })
    dest = PluginSpecHelper.tmp_path("misnamed-gz", "dest")

    assert_raises_message(
      Krikri::PluginHelpers::ReleaseExtract::NotAnArchiveError,
      /#{Regex.escape(path)}.*tar probe: .+; zip probe: .+\z/,
    ) do
      Krikri::PluginHelpers::ReleaseExtract.list_members(path)
    end

    assert_raises(Krikri::PluginHelpers::ReleaseExtract::NotAnArchiveError) do
      Krikri::PluginHelpers::ReleaseExtract.extract(path, dest)
    end
  end

  it "raises NotAnArchiveError for an ELF-header file misnamed .zip, reporting both probes" do
    path = PluginSpecHelper.tmp_path("misnamed-zip", "gh.zip")
    elf = Bytes[0x7f, 0x45, 0x4c, 0x46] + Bytes.new(4092) { |i| ((i * 7 + 13) % 251).to_u8 }
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, elf)

    assert_raises_message(
      Krikri::PluginHelpers::ReleaseExtract::NotAnArchiveError,
      /#{Regex.escape(path)}.*tar probe: .+; zip probe: .+\z/,
    ) do
      Krikri::PluginHelpers::ReleaseExtract.list_members(path)
    end
  end

  it "lists and extracts an empty tar as a zero-member archive" do
    tar_path = PluginSpecHelper.tmp_path("empty-tar", "empty.tar")
    build_tar(tar_path) { }
    dest = PluginSpecHelper.tmp_path("empty-tar", "dest")

    File.size(tar_path).must_equal(1024)
    Krikri::PluginHelpers::ReleaseExtract.list_members(tar_path).must_equal([] of String)
    Krikri::PluginHelpers::ReleaseExtract.extract(tar_path, dest).must_equal([] of String)
    Dir.exists?(dest).must_equal(true)
  end

  it "lists and extracts an empty zip as a zero-member archive" do
    zip_path = PluginSpecHelper.tmp_path("empty-zip", "empty.zip")
    build_zip(zip_path) { }
    dest = PluginSpecHelper.tmp_path("empty-zip", "dest")

    File.size(zip_path).must_equal(22)
    Krikri::PluginHelpers::ReleaseExtract.list_members(zip_path).must_equal([] of String)
    Krikri::PluginHelpers::ReleaseExtract.extract(zip_path, dest).must_equal([] of String)
    Dir.exists?(dest).must_equal(true)
  end

  it "raises NotAnArchiveError for a zero-byte file" do
    path = PluginSpecHelper.tmp_path("zero-byte", "empty.bin")
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, Bytes.empty)

    assert_raises_message(Krikri::PluginHelpers::ReleaseExtract::NotAnArchiveError, /file is empty/) do
      Krikri::PluginHelpers::ReleaseExtract.list_members(path)
    end
  end

  it "skips PAX global header entries (metadata, never members)" do
    tar_path = PluginSpecHelper.tmp_path("pax-global", "t.tar")
    build_tar(tar_path) do |tar|
      tar.write_header(tar_header("pax_global_header", "", flag: 'g'))
      tar_add_file(tar, "bin/tool", "tool\n")
    end
    dest = PluginSpecHelper.tmp_path("pax-global", "dest")

    Krikri::PluginHelpers::ReleaseExtract.list_members(tar_path).must_equal(["bin/tool"])
    Krikri::PluginHelpers::ReleaseExtract.extract(tar_path, dest).must_equal(["bin/tool"])
  end

  it "rejects a file-in-path collision cleanly" do
    tar_path = PluginSpecHelper.tmp_path("collision", "t.tar")
    build_tar(tar_path) do |tar|
      tar_add_file(tar, "a", "file\n")
      tar_add_file(tar, "a/b", "nested\n")
    end
    dest = PluginSpecHelper.tmp_path("collision", "dest")

    assert_raises_message(Krikri::PluginHelpers::ReleaseExtract::UnsafeMemberError, /collision/) do
      Krikri::PluginHelpers::ReleaseExtract.extract(tar_path, dest)
    end
    Dir.exists?(dest).must_equal(false)
  end

  it "normalizes member names through the one shared form" do
    Krikri::PluginHelpers::ReleaseExtract.normalize_member_path("a/./b//c/").must_equal("a/b/c")
    Krikri::PluginHelpers::ReleaseExtract.normalize_member_path("./x").must_equal("x")
    assert_raises(Krikri::PluginHelpers::ReleaseExtract::UnsafeMemberError) do
      Krikri::PluginHelpers::ReleaseExtract.normalize_member_path("../x")
    end
  end
end
