require "../minitest_helper"
require "file_utils"
require "json"

# Real apt.py's install() applies the task's behavioural flags to its
# apt-get command line: `only_upgrade` skips a package that is not
# installed at all (`if not installed and only_upgrade: continue`), and
# `force`/`autoremove` add --force-yes/--auto-remove. This OS-agnostic
# `package:` apt backend built its own bare `apt-get install -y <dpkg
# opts> <names>` line, so it installed a not-installed package under
# only_upgrade and dropped the other flags while its check-mode twin
# applied them.
ONLY_UPGRADE_NAME = "krikri-pkg-apt-only-upgrade-612"
FLAGS_NAME        = "krikri-pkg-apt-flags-612"

private def with_package_apt_install_shims(&)
  dir = PluginSpecHelper.tmp_path("package-apt-install-flags")
  log = File.join(dir, "apt-get-calls")
  Dir.mkdir_p(dir)
  File.write(File.join(dir, "dpkg-query"), "#!/bin/sh\nexit 1\n")
  File.write(File.join(dir, "apt-cache"), <<-'SH')
    #!/bin/sh
    name=$(echo "$*" | sed 's/.* //')
    printf '%s:\n  Installed: (none)\n  Candidate: 3.0\n  Version table:\n     3.0 500\n' "$name"
    SH
  File.write(File.join(dir, "apt-get"), "#!/bin/sh\nprintf '%s\\n' \"$*\" >> '#{log}'\necho '0 upgraded, 1 newly installed, 0 to remove and 0 not upgraded.'\nexit 0\n")
  File.write(File.join(dir, "apt-mark"), "#!/bin/sh\nexit 0\n")
  File.write(File.join(dir, "stat"), "#!/bin/sh\necho 100\n")
  ["dpkg-query", "apt-cache", "apt-get", "apt-mark", "stat"].each { |bin| File.chmod(File.join(dir, bin), 0o755) }
  env = {"PATH" => "#{dir}:/usr/bin:/bin"}.to_json
  begin
    yield env, log
  ensure
    FileUtils.rm_rf(dir)
  end
end

describe "package:/apt real-run behavioural flags" do
  it "skips a not-installed package under only_upgrade without calling apt-get" do
    with_package_apt_install_shims do |env, log|
      result = PluginSpecHelper.run("package", {
        "name"         => ONLY_UPGRADE_NAME,
        "state"        => "present",
        "only_upgrade" => "true",
        "use"          => "apt",
        "_environment" => env,
      })

      result["changed"].as_bool.must_equal(false)
      result.as_h.has_key?("failed").must_equal(false)
      calls = File.exists?(log) ? File.read(log) : ""
      calls.includes?("install").must_equal(false)
    end
  end

  it "does not install a not-installed package under only_upgrade at state: latest" do
    with_package_apt_install_shims do |env, log|
      # Real's install() skips it for the latest path too (the
      # `not installed and only_upgrade` continue is unconditional), so
      # nothing is selected and apt-get never runs. The selection must not
      # fall back to "install everything" when it comes up empty.
      result = PluginSpecHelper.run("package", {
        "name"         => ONLY_UPGRADE_NAME,
        "state"        => "latest",
        "only_upgrade" => "true",
        "use"          => "apt",
        "_environment" => env,
      })

      result["changed"].as_bool.must_equal(false)
      result.as_h.has_key?("failed").must_equal(false)
      calls = File.exists?(log) ? File.read(log) : ""
      calls.includes?("install").must_equal(false)
    end
  end

  it "carries force and autoremove on a real install's apt-get command" do
    with_package_apt_install_shims do |env, log|
      PluginSpecHelper.run("package", {
        "name"         => FLAGS_NAME,
        "state"        => "present",
        "force"        => "true",
        "autoremove"   => "true",
        "use"          => "apt",
        "_environment" => env,
      })

      command = File.read(log)
      command.includes?("--force-yes").must_equal(true)
      command.includes?("--auto-remove").must_equal(true)
      command.includes?("#{FLAGS_NAME}=3.0").must_equal(true)
    end
  end
end
