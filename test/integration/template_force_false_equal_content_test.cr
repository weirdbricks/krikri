require "../minitest_helper"
require "file_utils"

# template: force: false against an EXISTING dest reports the bare
# {dest, src, changed: false} no-op - it never reaches the equal-content
# attribute reconciliation, because real's copy action's
# `dest_status['exists'] and not force` early return happens before it
# computes either checksum (plugins/action/copy.py, _copy_file). The
# plugin's old gate was `changed && ... !force`, so an idempotent
# force: false run fell through to the attribute reconciliation and could
# report changed: true (and did chmod/chown the dest).
describe "template plugin - force: false on an equal-content dest" do
  it "returns the bare dest/src/changed no-op and leaves a stale mode alone" do
    dir = PluginSpecHelper.tmp_path("template-forcefalse-equal")
    FileUtils.mkdir_p(dir)
    dest = File.join(dir, "rendered.conf")
    File.write(dest, "same\n")
    File.chmod(dest, 0o644)

    result = PluginSpecHelper.run("template", {
      "content" => "same\n",
      "dest"    => dest,
      "mode"    => "0600",
      "force"   => "false",
    })

    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    result["changed"].as_bool.must_equal(false)
    result["dest"].as_s.must_equal(dest)
    result["src"].as_s.must_equal("template")
    # The equal-content branch's keys (path/checksum/stat block) are not
    # part of this shape at all.
    hash = result.as_h
    {"path", "checksum", "mode", "owner", "size"}.each do |key|
      hash.has_key?(key).must_equal(false)
    end
    # No attribute reconciliation ran either.
    File.info(dest).permissions.value.must_equal(0o644)
  ensure
    FileUtils.rm_rf(dir) if dir
  end

  it "still reports the no-op for an equal-content dest whose content was never written" do
    dir = PluginSpecHelper.tmp_path("template-forcefalse-untouched")
    FileUtils.mkdir_p(dir)
    dest = File.join(dir, "kept.conf")
    File.write(dest, "kept\n")

    result = PluginSpecHelper.run("template", {
      "content" => "kept\n",
      "dest"    => dest,
      "force"   => "false",
    })

    result["changed"].as_bool.must_equal(false)
    File.read(dest).must_equal("kept\n")
  ensure
    FileUtils.rm_rf(dir) if dir
  end
end
