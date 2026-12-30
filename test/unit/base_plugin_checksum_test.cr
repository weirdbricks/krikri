require "../minitest_helper"
require "../../src/krikri/base_plugin"

private class ChecksumProbe < Krikri::BasePlugin
  def execute : Krikri::PluginResult
    Krikri::PluginResult.new(changed: false, failed: false, msg: "probe")
  end

  def checksum(path : String, algorithm : String) : String
    native_checksum(path, algorithm)
  end
end

private def checksum_probe : ChecksumProbe
  config = JSON.parse(%({"host": {"name": "localhost", "user": "root", "port": 22}, "params": {}, "vars": {}}))
  ChecksumProbe.new(config)
end

describe "BasePlugin#native_checksum" do
  it "rejects an arbitrary shake_* name as an unknown algorithm, not a SHAKE crash" do
    path = PluginSpecHelper.tmp_path("checksum.txt")
    File.write(path, "checksum probe\n")

    error = assert_raises(Krikri::UnknownHashAlgorithmError) do
      checksum_probe.checksum(path, "shake_foo")
    end
    error.message.must_equal(
      "Could not hash file '#{path}' with algorithm 'shake_foo'. " \
      "Available algorithms: #{Krikri::BasePlugin::HASH_ALGORITHMS.join(", ")}"
    )
  end

  it "keeps the SHAKE hexdigest crash for the exact shake_128 and shake_256 names" do
    path = PluginSpecHelper.tmp_path("checksum.txt")
    File.write(path, "checksum probe\n")

    %w[shake_128 shake_256].each do |algorithm|
      error = assert_raises(Krikri::UnknownHashAlgorithmError) do
        checksum_probe.checksum(path, algorithm)
      end
      error.message.must_equal(Krikri::BasePlugin::SHAKE_HEXDIGEST_ERROR)
    end
  end
end
