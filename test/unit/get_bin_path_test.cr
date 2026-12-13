require "../minitest_helper"
require "../../src/krikri/plugin_helpers/get_bin_path"

# Regression anchor for the 2026-09-13 ad-hoc CLI comparison sweep:
# modprobe (and ufw) reported false success on hosts missing their
# underlying binary - krikri's `modprobe: name=x state=absent` returned
# "already unloaded" success in a container with no modprobe binary at
# all, where Ansible fails at module start with
# get_bin_path(required=True)'s exact message, before any state check.
#
# Both halves of that behaviour live in this one module now (issue
# #2472): the wording every plugin reports, and the probe that decides
# whether it reports at all. The probe used to be a shell script copied
# into BasePlugin and ~10 plugins, each copy drifted from basic.py's
# search order.
describe Krikri::PluginHelpers::GetBinPath do
  describe ".missing_executable_error" do
    it "matches Ansible's get_bin_path(required=True) failure, byte for byte" do
      # Live-captured from `ansible localhost -c local -m
      # community.general.modprobe -a "name=nonexistentmod123
      # state=absent"` in a container with no modprobe binary
      # (ansible-core 2.19.11).
      Krikri::PluginHelpers::GetBinPath.missing_executable_error(
        "modprobe",
        "/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
      ).must_equal(
        "Failed to find required executable \"modprobe\" in paths: " \
        "/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
      )
    end

    it "names whichever binary is missing" do
      Krikri::PluginHelpers::GetBinPath.missing_executable_error("grep", "/usr/bin:/bin")
        .must_include("\"grep\"")
    end
  end

  # Runs the generated probe in a real shell with a pinned PATH - what a
  # plugin's remote_exec does on the target. The PATH is this child
  # process's, not the suite's, so no serial! is needed.
  private def runner_for(path : String) : Krikri::PluginHelpers::GetBinPath::Runner
    ->(script : String) {
      output = IO::Memory.new
      status = Process.run("sh", ["-c", script], env: {"PATH" => path},
        output: output, error: Process::Redirect::Close)
      {exit_code: status.exit_code, stdout: output.to_s, stderr: ""}
    }
  end

  private def make_executable(dir : String, name : String) : String
    Dir.mkdir_p(dir)
    path = File.join(dir, name)
    File.write(path, "#!/bin/sh\nexit 0\n")
    File.chmod(path, 0o755)
    path
  end

  describe ".find" do
    it "reports the PATH verbatim, repeats and empty entries included, then the sbin dirs" do
      scratch = PluginSpecHelper.tmp_path("get-bin-path-report")
      first = File.join(scratch, "first")
      second = File.join(scratch, "second")
      Dir.mkdir_p(first)
      Dir.mkdir_p(second)

      found, searched = Krikri::PluginHelpers::GetBinPath.find(
        runner_for("#{first}:#{second}:#{first}:"), "no-such-binary-anywhere")

      found.must_be_nil
      # Ansible splits $PATH and quotes the list untouched (basic.py
      # appends the split list as-is and only skips falsy entries while
      # searching): the repeated `first` really is repeated, and the
      # trailing empty entry is in the reported list.
      searched.split(':', remove_empty: false)[0, 4].must_equal([first, second, first, ""])
      searched.includes?("/usr/sbin").must_equal(Dir.exists?("/usr/sbin"))
    end

    it "searches the module's own opt_dirs before $PATH, skipping ones that do not exist" do
      scratch = PluginSpecHelper.tmp_path("get-bin-path-opt-dirs")
      opt_dir = File.join(scratch, "opt")
      missing_opt = File.join(scratch, "missing")
      path_dir = File.join(scratch, "path")
      opt_binary = make_executable(opt_dir, "krikri-probe")
      make_executable(path_dir, "krikri-probe")

      found, _ = Krikri::PluginHelpers::GetBinPath.find(
        runner_for(path_dir), "krikri-probe", [missing_opt, opt_dir])

      found.must_equal(opt_binary)
    end

    it "never takes a directory as the binary, even one named after it" do
      scratch = PluginSpecHelper.tmp_path("get-bin-path-directory")
      dir = File.join(scratch, "bin")
      Dir.mkdir_p(File.join(dir, "krikri-probe"))
      path_dir = File.join(scratch, "real")
      real_binary = make_executable(path_dir, "krikri-probe")

      found, _ = Krikri::PluginHelpers::GetBinPath.find(runner_for("#{dir}:#{path_dir}"), "krikri-probe")

      found.must_equal(real_binary)
    end
  end

  describe ".find_many" do
    it "resolves several binaries in one probe and reports the searched list once" do
      scratch = PluginSpecHelper.tmp_path("get-bin-path-many")
      dir = File.join(scratch, "bin")
      one = make_executable(dir, "krikri-one")
      two = make_executable(dir, "krikri-two")

      found, searched = Krikri::PluginHelpers::GetBinPath.find_many(
        runner_for(dir), %w[krikri-one krikri-two krikri-missing])

      found["krikri-one"].must_equal(one)
      found["krikri-two"].must_equal(two)
      # A probed-but-missing name is an empty value, not an absent key: the
      # modules that resolve a whole tool set index @bins[name].empty?.
      found["krikri-missing"].must_equal("")
      searched.starts_with?(dir).must_equal(true, searched)
    end

    it "reports the canonical sbin dirs when the search deliberately goes wider" do
      scratch = PluginSpecHelper.tmp_path("get-bin-path-reported")
      dir = File.join(scratch, "bin")
      Dir.mkdir_p(dir)

      # ufw's shape: search /bin and /usr/bin as well, but quote the
      # directories real ansible's get_bin_path would have reported.
      _, searched = Krikri::PluginHelpers::GetBinPath.find_many(
        runner_for(dir), %w[krikri-missing],
        extra_dirs: %w[/bin /usr/bin], report_extra_dirs: %w[/bin])

      searched.includes?("/usr/bin").must_equal(false)
      searched.split(':').includes?("/bin").must_equal(Dir.exists?("/bin"))
    end
  end
end
