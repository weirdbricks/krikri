require "../minitest_helper"

# Regression spec for the requirement re-serialization pip.py performs on
# every `name:` entry (issue #2132). real appends `to_native(Package(pkg))`
# - `str(packaging's Requirement)` - to the pip argv, so extras and version
# specifiers come out sorted and the result's `cmd` key echoes THAT
# spelling. ome.ice's `name: ["zeroc-ice>=3.6,<3.7"]` reached real pip as
# `zeroc-ice<3.7,>=3.6` (verified against ansible-core 2.21.6 on this
# box) while krikri passed the role's own order through.
#
# Driven through the real plugin binary with a fake pip that records its
# install arguments, so the spec asserts the requirement pip received.
describe "pip: requirement re-serialization" do
  it "sorts comma-separated version specifiers" do
    with_canonicalizing_fake_pip do |script, recorded|
      result = PluginSpecHelper.run("pip", {
        "name"       => "zeroc-ice>=3.6,<3.7",
        "executable" => script,
      })

      (result["failed"]?.try(&.as_bool) || false).must_equal(false)
      File.read(recorded).chomp.must_equal("zeroc-ice<3.7,>=3.6")
    end
  end

  it "sorts extras inside the bracket" do
    with_canonicalizing_fake_pip do |script, recorded|
      result = PluginSpecHelper.run("pip", {
        "name"       => "horovod[pytorch,keras]",
        "executable" => script,
      })

      (result["failed"]?.try(&.as_bool) || false).must_equal(false)
      File.read(recorded).chomp.must_equal("horovod[keras,pytorch]")
    end
  end

  it "drops whitespace around the specifier" do
    with_canonicalizing_fake_pip do |script, recorded|
      result = PluginSpecHelper.run("pip", {
        "name"       => "urllib3 >= 1.0 , < 2",
        "executable" => script,
      })

      (result["failed"]?.try(&.as_bool) || false).must_equal(false)
      File.read(recorded).chomp.must_equal("urllib3<2,>=1.0")
    end
  end

  it "leaves an unparsable reference verbatim" do
    with_canonicalizing_fake_pip do |script, recorded|
      result = PluginSpecHelper.run("pip", {
        "name"       => "/tmp/krikri-pip-package.tar.gz",
        "executable" => script,
      })

      (result["failed"]?.try(&.as_bool) || false).must_equal(false)
      File.read(recorded).chomp.must_equal("/tmp/krikri-pip-package.tar.gz")
    end
  end
end

# Writes a fake pip shell script that records every `install` argument
# (one per line, in order) and reports a successful install, hands the
# script and recording paths to the caller, and cleans up after.
private def with_canonicalizing_fake_pip(&)
  dir = File.join(Dir.tempdir, "krikri-pip-canonical-#{Process.pid}-#{rand(100000)}")
  Dir.mkdir(dir)
  script = File.join(dir, "fakepip")
  recorded = File.join(dir, "install-args")
  body = %(#!/bin/sh\nif [ "$1" = "install" ]; then shift; printf '%s\\n' "$@" > #{Process.quote(recorded)}; echo "Successfully installed"; exit 0; fi\nexit 0\n)
  File.write(script, body)
  File.chmod(script, 0o755)
  begin
    yield script, recorded
  ensure
    File.delete(script)
    File.delete(recorded) if File.exists?(recorded)
    Dir.delete(dir)
  end
end
