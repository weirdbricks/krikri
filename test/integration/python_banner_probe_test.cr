require "../minitest_helper"
require "file_utils"

# The -vv startup banner's python probe, run against a fake python3 that the
# probe finds first on PATH. The env is handed to the child only, so the
# suite's own PATH and ENV stay as they are.
private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")

raise "bin/krikri-playbook and bin/plugins/ missing - run ./build.sh first" unless File.exists?(BINARY) && Dir.exists?(File.join(PROJECT_ROOT, "bin", "plugins"))

private PROBE_WARNING = "krikri-playbook: warning: python environment probe failed"

# A PATH whose first entry holds a fake python3 printing *body*. With no
# body the PATH is an empty directory alone, so no python3 can be found.
private def probe_path(name : String, body : String?) : String
  dir = PluginSpecHelper.tmp_path("banner-probe-#{name}")
  FileUtils.rm_rf(dir)
  Dir.mkdir_p(dir)
  return dir unless body
  script = File.join(dir, "python3")
  File.write(script, "#!/bin/sh\necho '#{body}'\n")
  File.chmod(script, 0o755)
  "#{dir}:#{ENV["PATH"]}"
end

private def run_banner(name : String, body : String?, args : Array(String)) : {String, String}
  playbook = PluginSpecHelper.tmp_path("banner-probe-#{name}.yml")
  File.write(playbook, <<-YAML)
    - hosts: localhost
      connection: local
      gather_facts: false
      tasks:
        - ansible.builtin.debug:
            msg: banner probe
    YAML
  home = PluginSpecHelper.tmp_path("banner-probe-#{name}-home")
  Dir.mkdir_p(home)
  stdout = IO::Memory.new
  stderr = IO::Memory.new
  Process.run(BINARY, args + [playbook], output: stdout, error: stderr, chdir: PROJECT_ROOT,
    env: {"PATH" => probe_path(name, body), "HOME" => home, "LANG" => "C.UTF-8"})
  {stdout.to_s, stderr.to_s}
end

describe "the -vv banner with a python3 probe that fails" do
  it "omits the python lines and reports the failed probe once on stderr at -vv" do
    stdout, stderr = run_banner("garbage", "this is not json", ["-vv"])

    stdout.must_include("ansible-playbook [core ")
    stdout.wont_include("ansible python module location = ")
    stdout.wont_include("python version = ")
    stderr.lines.count(&.includes?(PROBE_WARNING)).must_equal(1)
    stderr.must_include("the -vv banner omits the ansible location and python version lines")
  end

  it "omits the python lines when the probe prints JSON of the wrong shape" do
    stdout, stderr = run_banner("wrong-shape", %([1, 2]), ["-vv"])

    stdout.wont_include("ansible python module location = ")
    stdout.wont_include("python version = ")
    stderr.must_include("the probe did not print a JSON object")
  end

  it "omits the python lines when no python3 exists on PATH at -vv" do
    stdout, stderr = run_banner("missing", nil, ["-vv"])

    stdout.must_include("ansible-playbook [core ")
    stdout.wont_include("ansible python module location = ")
    stderr.must_include(PROBE_WARNING)
  end

  it "prints no probe warning on a run without -vv" do
    _stdout, stderr = run_banner("quiet", "this is not json", [] of String)

    stderr.wont_include(PROBE_WARNING)
  end
end
