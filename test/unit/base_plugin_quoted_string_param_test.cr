require "../minitest_helper"
require "../../src/krikri/base_plugin"

private class QuotedStringParamProbe < Krikri::BasePlugin
  def execute : Krikri::PluginResult
    Krikri::PluginResult.new(changed: false, failed: false)
  end

  def resolve_aliases!(spec : Hash(String, Array(String)), drop_alias : Bool = false) : Nil
    resolve_param_aliases!(spec, drop_alias)
  end
end

private def quoted_string_param_probe(params : Hash(String, String)) : QuotedStringParamProbe
  config = JSON.parse({
    "host"   => {"name" => "localhost", "user" => "root", "port" => 22},
    "params" => params,
    "vars"   => {} of String => String,
  }.to_json)
  QuotedStringParamProbe.new(config)
end

describe "BasePlugin quoted string params" do
  it "records the quoted-string marker and demotes to the unescaped string" do
    payload = Krikri.escape_user_markers("[\"/tmp\",\"\u{E000}raw\"]")
    marked = Krikri::QUOTED_STRING_PARAM_PREFIX + JSON::Any.new(payload).to_json
    probe = quoted_string_param_probe({
      "paths"  => marked,
      "plain"  => "[\"/tmp\"]",
      "number" => "5",
    })

    probe.quoted_string_param?("paths").must_equal(true)
    probe.params["paths"].must_equal("[\"/tmp\",\"\u{E000}raw\"]")
    probe.quoted_string_param?("plain").must_equal(false)
    probe.params["plain"].must_equal("[\"/tmp\"]")
    probe.quoted_string_param?("number").must_equal(false)
    probe.params["number"].must_equal("5")
  end

  it "mirrors the quoted-string marker from an alias key to its canonical key" do
    payload = "[\"/tmp/qdir\"]"
    marked = Krikri::QUOTED_STRING_PARAM_PREFIX + JSON::Any.new(payload).to_json
    probe = quoted_string_param_probe({"path" => marked})

    probe.resolve_aliases!({"paths" => ["path"]})

    probe.params["paths"].must_equal(payload)
    probe.quoted_string_param?("paths").must_equal(true)
  end

  it "clears a stale canonical marker when a plain alias overwrites it" do
    marked = Krikri::QUOTED_STRING_PARAM_PREFIX + JSON::Any.new("[\"/tmp/qdir\"]").to_json
    probe = quoted_string_param_probe({
      "paths" => marked,
      "path"  => "/tmp/plain",
    })

    probe.resolve_aliases!({"paths" => ["path"]})

    probe.params["paths"].must_equal("/tmp/plain")
    probe.quoted_string_param?("paths").must_equal(false)
  end

  it "drops the alias marker from a quoted param when drop_alias pops the alias" do
    marked = Krikri::QUOTED_STRING_PARAM_PREFIX + JSON::Any.new("[\"/tmp/qdir\"]").to_json
    probe = quoted_string_param_probe({"path" => marked})

    probe.resolve_aliases!({"paths" => ["path"]}, drop_alias: true)

    probe.params.has_key?("path").must_equal(false)
    probe.quoted_string_param?("path").must_equal(false)
    probe.quoted_string_param?("paths").must_equal(true)
  end
end
