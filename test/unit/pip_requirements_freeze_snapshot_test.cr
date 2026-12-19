require "../minitest_helper"

# Regression spec for issue #2194 (grzegorznowak.query_exporter, round
# 29936378): real ansible-core's pip.py takes a `pip freeze` snapshot
# BEFORE and AFTER every requirements:/VCS install (`if requirements or
# has_vcs: _get_packages(...)`) and derives `changed` from the two
# snapshots differing. The role's venv pip could not import distutils, so
# both of real ansible's probes failed and the task died reporting the
# probe's argv (`[<venv>/bin/pip3, "freeze"]`), while this engine skipped
# the snapshot entirely and reported the `pip3 install -r ...` command it
# never got to run. Both engines failed the task; the transcript differed.
#
# Driven through the real plugin binary via PluginSpecHelper with fake pip
# executables, so the spec needs no real pip, network or host mutation.
describe "pip: requirements freeze snapshot" do
  it "fails at the freeze probe with the probe's own argv when pip cannot list packages" do
    with_freeze_probe_failing_pip do |script, requirements|
      result = PluginSpecHelper.run("pip", {
        "executable"   => script,
        "requirements" => requirements,
      })

      result["failed"].as_bool.must_equal(true)
      result["cmd"].as_a.map(&.as_s).must_equal([script, "freeze"])
      result["msg"].as_s.starts_with?("\n:stderr: ").must_equal(true)
      result["msg"].as_s.must_include("No module named 'distutils.cmd'")
      # The install must never have run: real ansible dies in the probe.
      result["msg"].as_s.includes?("install ran").must_equal(false)
    end
  end

  it "fails a check-mode probe with the fallback freeze argv" do
    with_freeze_probe_failing_pip do |script, _requirements|
      result = PluginSpecHelper.run("pip", {
        "executable"          => script,
        "name"                => "pip",
        "_ansible_check_mode" => "true",
      })

      result["failed"].as_bool.must_equal(true)
      result["cmd"].as_a.map(&.as_s).must_equal([script, "freeze"])
      result["msg"].as_s.must_include("No module named 'distutils.cmd'")
    end
  end

  it "reports changed from the before/after snapshot, not pip's own output" do
    with_freeze_after_install_pip("bar==2.0") do |script, requirements|
      result = PluginSpecHelper.run("pip", {
        "executable"   => script,
        "requirements" => requirements,
      })

      (result["failed"]?.try(&.as_bool) || false).must_equal(false)
      result["changed"].as_bool.must_equal(true)
    end
  end

  it "reports ok when the two snapshots match" do
    with_freeze_after_install_pip(nil) do |script, requirements|
      result = PluginSpecHelper.run("pip", {
        "executable"   => script,
        "requirements" => requirements,
      })

      (result["failed"]?.try(&.as_bool) || false).must_equal(false)
      result["changed"].as_bool.must_equal(false)
    end
  end
end

# Fake pip whose `list --format=freeze` and `freeze` both fail the way the
# role's distutils-less venv pip did; an `install` would be the bug, so it
# exits noisily.
private def with_freeze_probe_failing_pip(&)
  dir = PluginSpecHelper.tmp_path("pip-freeze-probe")
  Dir.mkdir(dir)
  script = File.join(dir, "pip3")
  requirements = File.join(dir, "requirements.txt")
  File.write(requirements, "cx-Oracle==8.3.0\n")
  File.write(script, <<-SHELL)
    #!/bin/sh
    if [ "$1" = "install" ]; then
      echo "install ran" >&2
      exit 3
    fi
    echo "Traceback (most recent call last):" >&2
    echo "ModuleNotFoundError: No module named 'distutils.cmd'" >&2
    exit 1
    SHELL
  File.chmod(script, 0o755)
  begin
    yield script, requirements
  ensure
    File.delete(script)
    File.delete(requirements)
    Dir.delete(dir)
  end
end

# Fake pip that always lists "foo==1.0" and, once `install` has run, also
# the extra requirement line pip would have installed (nil keeps the
# snapshot identical). Neither run prints "Successfully installed", so the
# snapshot comparison is the only thing that can report changed.
private def with_freeze_after_install_pip(after_extra : String?, &)
  dir = PluginSpecHelper.tmp_path("pip-freeze-diff")
  Dir.mkdir(dir)
  script = File.join(dir, "pip3")
  requirements = File.join(dir, "requirements.txt")
  state = File.join(dir, "installed")
  File.write(requirements, "bar==2.0\n")
  after = after_extra.nil? ? "foo==1.0" : "foo==1.0\n#{after_extra}"
  File.write(script, <<-SHELL)
    #!/bin/sh
    if [ "$1" = "install" ]; then
      : > #{Process.quote(state)}
      echo "Collecting bar==2.0"
      exit 0
    fi
    if [ -f #{Process.quote(state)} ]; then
      printf '#{after}\\n'
    else
      printf 'foo==1.0\\n'
    fi
    exit 0
    SHELL
  File.chmod(script, 0o755)
  begin
    yield script, requirements
  ensure
    File.delete(script)
    File.delete(requirements)
    File.delete(state) if File.exists?(state)
    Dir.delete(dir)
  end
end
