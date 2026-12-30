require "../minitest_helper"
require "../../src/krikri/base_plugin"

private class BytesReprProbePlugin < Krikri::BasePlugin
  def execute : Krikri::PluginResult
    Krikri::PluginResult.new(changed: false, failed: false)
  end

  def bytes_repr(path : String) : String
    python_bytes_repr(path)
  end
end

private def bytes_repr_probe : BytesReprProbePlugin
  config = JSON.parse(%({"host": {"name": "localhost", "user": "root", "port": 22}, "params": {}, "vars": {}}))
  BytesReprProbePlugin.new(config)
end

describe "BasePlugin#python_bytes_repr" do
  it "escapes backslashes, control bytes and non-ASCII like CPython bytes repr" do
    probe = bytes_repr_probe
    probe.bytes_repr("/tmp/a\\b").must_equal("b'/tmp/a\\\\b'")
    probe.bytes_repr("/tmp/a\nb\tc\rd").must_equal("b'/tmp/a\\nb\\tc\\rd'")
    probe.bytes_repr("/tmp/\x01\x7f\xff").must_equal("b'/tmp/\\x01\\x7f\\xff'")
    probe.bytes_repr("/tmp/a'b").must_equal(%(b"/tmp/a'b"))
    probe.bytes_repr("/tmp/a'b\"c").must_equal("b'/tmp/a\\'b\"c'")
  end
end
