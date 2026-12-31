require "../minitest_helper"
require "../support/zip_fixtures"
require "file_utils"

describe "unarchive zip inspection batching (#3454)" do
  it "batches member stat and destination md5sum checks across a zip" do
    dir = PluginSpecHelper.tmp_path("unarchive-zip-batch-3454")
    FileUtils.rm_rf(dir)
    Dir.mkdir_p(dir)
    names = ["a.txt", "b.txt", "c.txt"]
    src = File.join(dir, "batch.zip")
    fixture_time = Time.utc(2024, 1, 2, 3, 4, 6)
    ZipFixtures.build(src, names.map { |name| ZipFixtures.file(name, "content #{name}\n", fixture_time) })
    dest = File.join(dir, "dest")
    Dir.mkdir_p(dest)
    first = PluginSpecHelper.run("unarchive", {"src" => src, "dest" => dest, "remote_src" => "true"})
    first["changed"].as_bool.must_equal(true)

    log = File.join(dir, "calls.log")
    shim_dir = File.join(dir, "bin")
    Dir.mkdir_p(shim_dir)
    {"stat", "md5sum", "unzip"}.each do |name|
      real = ["/usr/bin/#{name}", "/bin/#{name}"].find { |candidate| File.exists?(candidate) }
      next unless real
      shim = File.join(shim_dir, name)
      File.write(shim, "#!/bin/sh\necho '#{name}' \"$@\" >> \"$KRIKRI_CALLS\"\nexec #{real} \"$@\"\n")
      File.chmod(shim, 0o755)
    end
    result = PluginSpecHelper.run("unarchive", {"src" => src, "dest" => dest, "remote_src" => "true"},
      env: {"PATH" => "#{shim_dir}:#{ENV["PATH"]?}", "KRIKRI_CALLS" => log})
    result["changed"].as_bool.must_equal(false)

    calls = File.read(log).lines
    stat_batches = calls.select { |line| line.starts_with?("stat ") && line.includes?("%n") }
    stat_batches.size.must_equal(1)
    names.each { |name| stat_batches.first.must_include(File.join(dest, name)) }
    md5_batches = calls.select { |line| line.starts_with?("md5sum -z -- ") }
    md5_batches.size.must_equal(1)
    names.each { |name| md5_batches.first.must_include(File.join(dest, name)) }
  end

  it "chunks inspection commands below the argument length limit for a large zip (#3777)" do
    dir = PluginSpecHelper.tmp_path("unarchive-zip-chunk-3777")
    FileUtils.rm_rf(dir)
    Dir.mkdir_p(dir)
    names = (0...250).map { |i| "component_#{i}.txt" }
    src = File.join(dir, "big.zip")
    fixture_time = Time.utc(2024, 1, 2, 3, 4, 6)
    ZipFixtures.build(src, names.map { |name| ZipFixtures.file(name, "content #{name}\n", fixture_time) })
    dest = File.join(dir, "dest")
    Dir.mkdir_p(dest)
    first = PluginSpecHelper.run("unarchive", {"src" => src, "dest" => dest, "remote_src" => "true"})
    first["changed"].as_bool.must_equal(true)

    log = File.join(dir, "calls.log")
    shim_dir = File.join(dir, "bin")
    Dir.mkdir_p(shim_dir)
    {"stat", "md5sum", "unzip"}.each do |name|
      real = ["/usr/bin/#{name}", "/bin/#{name}"].find { |candidate| File.exists?(candidate) }
      next unless real
      shim = File.join(shim_dir, name)
      File.write(shim, "#!/bin/sh\necho '#{name}' \"$@\" >> \"$KRIKRI_CALLS\"\nexec #{real} \"$@\"\n")
      File.chmod(shim, 0o755)
    end
    result = PluginSpecHelper.run("unarchive", {"src" => src, "dest" => dest, "remote_src" => "true"},
      env: {"PATH" => "#{shim_dir}:#{ENV["PATH"]?}", "KRIKRI_CALLS" => log})
    result["changed"].as_bool.must_equal(false)

    calls = File.read(log).lines
    stat_batches = calls.select { |line| line.starts_with?("stat ") && line.includes?("%n") }
    stat_batches.size.must_equal(2)
    names.each do |name|
      stat_batches.any? { |batch| batch.includes?(File.join(dest, name)) }.must_equal(true)
    end
    md5_batches = calls.select { |line| line.starts_with?("md5sum -z -- ") }
    md5_batches.size.must_equal(2)
    names.each do |name|
      md5_batches.any? { |batch| batch.includes?(File.join(dest, name)) }.must_equal(true)
    end
  end
end
