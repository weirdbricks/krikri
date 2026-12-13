require "../minitest_helper"

# hostname command-strategy stub specs (issue #2537).
#
# The freebsd/openbsd/solaris and systemd strategies shell out to
# `hostname`/`hostnamectl`; these specs put stub binaries first on
# PATH (via the plugin child's env) so the argv order and the failure
# shapes are pinned without ever mutating the live kernel hostname.
# Every expected argv order and message below was live-verified
# against ansible-core 2.21.6 with the same stubs.
describe "hostname plugin command strategies (stub binaries)" do
  # A stub dir holding one logging `hostname` (and optionally
  # `hostnamectl`) that always reports `curhost` and never sets
  # anything. Returns {dir, log_path}.
  private def stub_bindir(with_hostnamectl : Bool = false) : {String, String}
    dir = PluginSpecHelper.tmp_path("hostname-stub-#{Random::Secure.hex(4)}")
    FileUtils.mkdir_p(dir)
    log = File.join(dir, "stub.log")
    File.write(File.join(dir, "hostname"), <<-SH)
      #!/bin/sh
      echo "hostname $*" >> #{log}
      if [ $# -eq 0 ]; then echo curhost; exit 0; fi
      exit 0
      SH
    if with_hostnamectl
      File.write(File.join(dir, "hostnamectl"), <<-SH)
        #!/bin/sh
        echo "hostnamectl $*" >> #{log}
        case "$*" in
          *status) echo curhost; exit 0 ;;
          *) exit 0 ;;
        esac
        SH
    end
    File.chmod(File.join(dir, "hostname"), 0o755)
    File.chmod(File.join(dir, "hostnamectl"), 0o755) if with_hostnamectl
    {dir, log}
  end

  private def stub_env(dir : String) : Hash(String, String)
    {"PATH" => "#{dir}:/usr/bin:/bin"}
  end

  it "freebsd real mode: hostname set runs before the permanent file write fails" do
    dir, log = stub_bindir
    result = PluginSpecHelper.run("hostname", {"name" => "newname", "use" => "freebsd"}, env: stub_env(dir))

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("failed to update hostname: [Errno 2] No such file or directory: '/etc/rc.conf.d/hostname'")
    File.read(log).must_equal("hostname \nhostname newname\n")
  end

  it "openbsd real mode: hostname set runs before the /etc/myname write fails" do
    dir, log = stub_bindir
    result = PluginSpecHelper.run("hostname", {"name" => "newname", "use" => "openbsd"}, env: stub_env(dir))

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("failed to update hostname: ")
    result["msg"].as_s.must_include("'/etc/myname'")
    File.read(log).must_equal("hostname \nhostname newname\n")
  end

  it "systemd real mode: permanent set precedes the transient set" do
    dir, log = stub_bindir(with_hostnamectl: true)
    result = PluginSpecHelper.run("hostname", {"name" => "newname", "use" => "systemd"}, env: stub_env(dir))

    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    result["changed"].as_bool.must_equal(true)
    File.read(log).must_equal(
      "hostnamectl --transient status\n" \
      "hostnamectl --static status\n" \
      "hostnamectl --pretty --static set-hostname newname\n" \
      "hostnamectl --transient set-hostname newname\n")
  end

  it "systemd check mode reads both names and sets neither" do
    dir, log = stub_bindir(with_hostnamectl: true)
    result = PluginSpecHelper.run("hostname",
      {"name" => "newname", "use" => "systemd", "_ansible_check_mode" => "true"}, env: stub_env(dir))

    result["changed"].as_bool.must_equal(true)
    result["diff"]["before"].as_s.must_equal("hostname = curhost\n")
    File.read(log).must_equal(
      "hostnamectl --transient status\n" \
      "hostnamectl --static status\n")
  end
end
