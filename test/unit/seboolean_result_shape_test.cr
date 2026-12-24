require "../minitest_helper"

# Pins plugins/seboolean.cr's failure wording for a boolean the target's
# policy does not define (kpg issue #1301). Real ansible.posix.seboolean 2.1.0
# reads the persistent branch through semanage_bool_exists() and the
# non-persistent branch through security_get_boolean_active(), so only the
# persistent branch fails with semanage's "not defined in persistent policy"
# text. The shims put the plugin on a SELinux host where `getenforce` reports
# Enforcing and `getsebool` cannot resolve the name, which no ordinary dev
# host can offer.
describe "seboolean plugin persistent unknown boolean (issue 1301)" do
  private def write_shim(dir : String, name : String, body : String) : Nil
    path = File.join(dir, name)
    File.write(path, "#!/bin/sh\n#{body}\n")
    File.chmod(path, 0o755)
  end

  private def selinux_shims(dir : String, getsebool_body : String, stored : String = "off") : Nil
    # The plugin's library gate asks the target's python3 whether real
    # seboolean.py's two imports would succeed, and its persistent
    # branch asks the same interpreter for the stored value - the stub
    # answers both probes (gate by its module-name shape, store by its
    # semanage probe).
    body = <<-SH
      for a in "$@"; do
        case "$a" in
          *semanage_bool_exists*) echo #{stored}; exit 0;;
          *"print(sys.executable)"*) printf '/usr/bin/python3\\n'; exit 0;;
          *selinux*) echo 'selinux=yes'; echo 'semanage=yes'; exit 0;;
        esac
      done
      exit 42
      SH
    write_shim(dir, "python3", body)
    %w[python3.14 python3.13 python3.12 python3.11 python3.10 python3.9 python3.8 python].each do |alias_name|
      File.symlink("python3", File.join(dir, alias_name))
    end
    write_shim(dir, "getenforce", %(echo Enforcing))
    write_shim(dir, "getsebool", getsebool_body)
  end

  private def run_with_shims(name : String, getsebool_body : String) : JSON::Any
    scratch = PluginSpecHelper.tmp_path("sebool-1301-#{Random::Secure.hex(4)}")
    Dir.mkdir_p(scratch)
    # Undefined in the store: real's persistent branch fails there
    # before any getsebool read.
    selinux_shims(scratch, getsebool_body, "undefined")

    PluginSpecHelper.run("seboolean",
      {"name" => name, "state" => "false", "persistent" => "true"},
      env: {"PATH" => "#{scratch}:/nonexistent-issue1301-path"})
  end

  it "fails with semanage's unknown-boolean wording and no extras" do
    result = run_with_shims("girroy", "exit 1")

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("SELinux boolean girroy is not defined in persistent policy")
    result["name"]?.must_be_nil
    result["persistent"]?.must_be_nil
    result["state"]?.must_be_nil
  end

  it "still reports name/persistent/state on a successful change" do
    scratch = PluginSpecHelper.tmp_path("sebool-1301-change-#{Random::Secure.hex(4)}")
    Dir.mkdir_p(scratch)
    # Stored on, desired off: the persistent write path runs.
    selinux_shims(scratch, %(echo 'girroy --> on'), "on")
    write_shim(scratch, "setsebool", "exit 0")

    result = PluginSpecHelper.run("seboolean",
      {"name" => "girroy", "state" => "false", "persistent" => "true"},
      env: {"PATH" => "#{scratch}:/nonexistent-issue1301-path"})

    result["failed"]?.must_be_nil
    result["changed"].as_bool.must_equal(true)
    result["name"].as_s.must_equal("girroy")
    result["persistent"].as_bool.must_equal(true)
    result["state"].as_bool.must_equal(false)
  end
end
