require "../minitest_helper"

# The classic suite created the fake a2mod binaries once in before_suite
# under the shared spec/tmp; minitest runs tests concurrently, so each
# test gets its own tmp_path subtree instead and the before_suite body
# became a before_each.
# Stub control/a2mod binaries with the same CLI surface as the real
# Debian scripts, so the plugin's whole decision flow (apache2ctl -M
# substring check, already-state short-circuits, check mode, configcheck
# fallback, failure messages) is exercised hermetically. The real
# a2enmod/a2dismod/apache2ctl behavior was verified live against a real
# Ubuntu 22.04 host with the actual apache2 package - see
# KNOWN_MISSING.md's apache2_module entry.
private def fake_bin_dir : String
  PluginSpecHelper.tmp_path("apache2-fake-bin")
end

describe "apache2_module plugin" do
  before_each do
    Dir.mkdir_p(fake_bin_dir)

    apache2ctl = File.join(fake_bin_dir, "apache2ctl")
    File.write(apache2ctl, <<-'SCRIPT')
    #!/bin/sh
    if [ "$1" = "-M" ]; then
      if [ -n "$FAKE_CONFIG_BROKEN" ]; then
        echo "AH00534: no MPM loaded" >&2
        exit 1
      fi
      cat "$FAKE_MODULES_FILE"
      exit 0
    fi
    if [ "$1" = "-V" ]; then
      echo "Server version: Apache/2.4.52 (Ubuntu)"
      if [ -n "$FAKE_THREADED" ]; then
        echo "  threaded:     yes"
      else
        echo "  threaded:     no"
      fi
      exit 0
    fi
    exit 64
    SCRIPT
    File.chmod(apache2ctl, 0o755)

    a2enmod = File.join(fake_bin_dir, "a2enmod")
    File.write(a2enmod, <<-'SCRIPT')
    #!/bin/sh
    name="$1"
    if [ "$name" = "does_not_exist" ]; then
      echo "ERROR: Module ${name} does not exist!" >&2
      exit 1
    fi
    if grep -q " ${name}_module " "$FAKE_MODULES_FILE"; then
      echo "Module ${name} already enabled"
    else
      echo "Enabling module ${name}."
      sed -i "1a\\ ${name}_module (shared)" "$FAKE_MODULES_FILE"
    fi
    SCRIPT
    File.chmod(a2enmod, 0o755)

    a2dismod = File.join(fake_bin_dir, "a2dismod")
    File.write(a2dismod, <<-'SCRIPT')
    #!/bin/sh
    if [ "$1" = "-f" ]; then
      shift
    fi
    name="$1"
    if ! grep -q " ${name}_module " "$FAKE_MODULES_FILE"; then
      echo "Module ${name} is already disabled"
    else
      echo "Disabling module ${name}."
      sed -i "/ ${name}_module /d" "$FAKE_MODULES_FILE"
    fi
    SCRIPT
    File.chmod(a2dismod, 0o755)
  end

  private def modules_path(name : String) : String
    PluginSpecHelper.tmp_path(name)
  end

  # A loaded-modules file shaped like `apache2ctl -M` output: the plugin's
  # enable test is a plain " <identifier>" substring check on it.
  private def write_modules_file(path : String, lines : Array(String))
    File.write(path, ["Loaded Modules:", ""].concat(lines).join("\n") + "\n")
  end

  private def env_for(modules_file : String, extra : Hash(String, String) = {} of String => String) : String
    env = {
      "PATH"              => "#{fake_bin_dir}:#{ENV["PATH"]}",
      "FAKE_MODULES_FILE" => modules_file,
    }.merge(extra)
    env.to_json
  end

  it "enables a module" do
    file = modules_path("apache2-enable.txt")
    write_modules_file(file, [" status_module (shared)"])

    result = PluginSpecHelper.run("apache2_module", {
      "name"         => "rewrite",
      "_environment" => env_for(file),
    })

    result["changed"].as_bool.must_equal(true)
    result["result"].as_s.must_equal("Module rewrite enabled")
    File.read(file).must_include(" rewrite_module (shared)")
  end

  it "is idempotent when the module is already enabled" do
    file = modules_path("apache2-idempotent.txt")
    write_modules_file(file, [" rewrite_module (shared)"])

    result = PluginSpecHelper.run("apache2_module", {
      "name"         => "rewrite",
      "_environment" => env_for(file),
    })

    result["changed"].as_bool.must_equal(false)
    result["result"].as_s.must_equal("Module rewrite enabled")
  end

  it "disables a module and is idempotent on a second disable" do
    file = modules_path("apache2-disable.txt")
    write_modules_file(file, [" rewrite_module (shared)"])

    result = PluginSpecHelper.run("apache2_module", {
      "name" => "rewrite", "state" => "absent", "_environment" => env_for(file),
    })
    result["changed"].as_bool.must_equal(true)
    result["result"].as_s.must_equal("Module rewrite disabled")
    File.read(file).wont_include("rewrite_module")

    second = PluginSpecHelper.run("apache2_module", {
      "name" => "rewrite", "state" => "absent", "_environment" => env_for(file),
    })
    second["changed"].as_bool.must_equal(false)
    second["result"].as_s.must_equal("Module rewrite disabled")
  end

  it "passes -f to a2dismod when force is set" do
    file = modules_path("apache2-force.txt")
    write_modules_file(file, [" rewrite_module (shared)"])

    result = PluginSpecHelper.run("apache2_module", {
      "name" => "rewrite", "state" => "absent", "force" => "true", "_environment" => env_for(file),
    })

    result["changed"].as_bool.must_equal(true)
    File.read(file).wont_include("rewrite_module")
  end

  it "reports the would-be change in check mode without touching anything" do
    file = modules_path("apache2-check-mode.txt")
    write_modules_file(file, [" status_module (shared)"])

    result = PluginSpecHelper.run("apache2_module", {
      "name" => "rewrite", "_ansible_check_mode" => "true", "_environment" => env_for(file),
    })

    result["changed"].as_bool.must_equal(true)
    result["result"].as_s.must_equal("Module rewrite enabled")
    File.read(file).wont_include("rewrite_module")
  end

  it "fails when a2enmod rejects the module" do
    file = modules_path("apache2-bad-module.txt")
    write_modules_file(file, [] of String)

    result = PluginSpecHelper.run("apache2_module", {
      "name" => "does_not_exist", "_environment" => env_for(file),
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("Failed to set module does_not_exist to enabled:")
    result["rc"].as_i.must_equal(1)
  end

  it "respects an explicit identifier when checking the enabled state" do
    file = modules_path("apache2-identifier.txt")
    write_modules_file(file, [" some_custom_identifier (shared)"])

    result = PluginSpecHelper.run("apache2_module", {
      "name"         => "custom_name",
      "identifier"   => "some_custom_identifier",
      "_environment" => env_for(file),
    })

    result["changed"].as_bool.must_equal(false)
    result["result"].as_s.must_equal("Module custom_name enabled")
  end

  it "applies the php identifier workaround automatically" do
    file = modules_path("apache2-php-identifier.txt")
    write_modules_file(file, [" php_module (shared)"])

    result = PluginSpecHelper.run("apache2_module", {
      "name" => "php8.2", "_environment" => env_for(file),
    })

    result["changed"].as_bool.must_equal(false)
    result["result"].as_s.must_equal("Module php8.2 enabled")
  end

  it "refuses to enable cgi under a threaded MPM" do
    file = modules_path("apache2-cgi-threaded.txt")
    write_modules_file(file, [" mpm_event_module (shared)"])

    result = PluginSpecHelper.run("apache2_module", {
      "name" => "cgi", "_environment" => env_for(file, {"FAKE_THREADED" => "1"}),
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Your MPM seems to be threaded, therefore enabling cgi module is not allowed.")
    File.read(file).wont_include(" cgi_module")
  end

  it "fails when neither apache2ctl nor apachectl exists" do
    result = PluginSpecHelper.run("apache2_module", {
      "name"         => "rewrite",
      "_environment" => %({"PATH": "/usr/bin:/bin"}),
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Neither of apache2ctl nor apachectl found. At least one apache control binary is necessary.")
  end

  it "fails on a broken config without ignore_configcheck" do
    file = modules_path("apache2-broken-config.txt")
    write_modules_file(file, [" status_module (shared)"])

    result = PluginSpecHelper.run("apache2_module", {
      "name" => "rewrite", "_environment" => env_for(file, {"FAKE_CONFIG_BROKEN" => "1"}),
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("Error executing")
  end

  # Real _set_state re-checks with a second apache2ctl -M even under
  # ignore_configcheck; a config still broken for another reason fails
  # the task, and the warning both probes raise is collected once
  # (issue #2581). The fake a2enmod successfully enables mpm_foo, so the
  # failure is purely the post-change -M still failing.
  it "fails when the post-change apache2ctl -M still cannot confirm the module" do
    file = modules_path("apache2-ignore-configcheck.txt")
    write_modules_file(file, [" status_module (shared)"])

    result = PluginSpecHelper.run("apache2_module", {
      "name"               => "mpm_foo",
      "ignore_configcheck" => "true",
      "_environment"       => env_for(file, {"FAKE_CONFIG_BROKEN" => "1"}),
    })

    result["failed"].as_bool.must_equal(true)
    result["changed"].as_bool.must_equal(false)
    result["msg"].as_s.must_include("Failed to set module mpm_foo to enabled:")
    warnings = result["warnings"].as_a.map(&.as_s)
    warnings.must_equal(["No MPM module loaded! apache2 reload AND other module actions will fail if no MPM module is loaded immediately."])
  end

  # warn_mpm_absent is a true silencer: real skips the warning entirely
  # for an mpm_ module's AH00534, rather than substituting the generic
  # "Error executing ..." text (issue #2581).
  it "suppresses the mpm warning under warn_mpm_absent: false" do
    file = modules_path("apache2-warn-mpm-off.txt")
    write_modules_file(file, [" status_module (shared)"])

    result = PluginSpecHelper.run("apache2_module", {
      "name"               => "mpm_foo",
      "ignore_configcheck" => "true",
      "warn_mpm_absent"    => "false",
      "_environment"       => env_for(file, {"FAKE_CONFIG_BROKEN" => "1"}),
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("Failed to set module mpm_foo to enabled:")
    result["warnings"]?.must_be_nil
  end

  # warn_mpm_absent only gates the AH00534-on-mpm_ warning; any other
  # broken-config warning still rides along.
  it "warns about a broken config for a non-mpm module even with warn_mpm_absent: false" do
    file = modules_path("apache2-warn-non-mpm-off.txt")
    write_modules_file(file, [" status_module (shared)"])

    result = PluginSpecHelper.run("apache2_module", {
      "name"               => "rewrite",
      "ignore_configcheck" => "true",
      "warn_mpm_absent"    => "false",
      "_environment"       => env_for(file, {"FAKE_CONFIG_BROKEN" => "1"}),
    })

    result["failed"].as_bool.must_equal(true)
    warnings = result["warnings"].as_a.map(&.as_s)
    warnings.size.must_equal(1)
    warnings.first.must_include("Error executing")
  end

  # Real's `if not identifier:` is Python truthiness: a whitespace-only
  # identifier is kept verbatim (Crystal's String#presence would drop it),
  # so the guessed name must not replace it (issue #2581).
  it "keeps a whitespace-only identifier verbatim" do
    file = modules_path("apache2-whitespace-identifier.txt")
    write_modules_file(file, [" rewrite_module (shared)"])

    result = PluginSpecHelper.run("apache2_module", {
      "name"         => "rewrite",
      "identifier"   => "   ",
      "_environment" => env_for(file),
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("Maybe the module identifier (   ) was guessed incorrectly.")
  end

  # Real 12.5.0's AnsibleModule._check_locale leaves the module process
  # locale alone for run_command children; only 13.5.1 forces
  # LANGUAGE/LC_ALL=C per command. The plugin must not carry that
  # export, or an a2mod wrapper's own localized output differs.
  it "does not force LANGUAGE/LC_ALL on the a2mod command" do
    file = modules_path("apache2-locale.txt")
    write_modules_file(file, [" status_module (shared)"])

    env_dir = PluginSpecHelper.tmp_path("apache2-locale-bin")
    Dir.mkdir_p(env_dir)
    File.write(File.join(env_dir, "a2enmod"), <<-'SCRIPT')
    #!/bin/sh
    echo "ENV-LANGUAGE=[$LANGUAGE] ENV-LC_ALL=[$LC_ALL]"
    exit 0
    SCRIPT
    File.chmod(File.join(env_dir, "a2enmod"), 0o755)

    env = {
      "PATH"              => "#{env_dir}:#{fake_bin_dir}:/usr/bin:/bin",
      "FAKE_MODULES_FILE" => file,
      "LANGUAGE"          => "inherited",
      "LC_ALL"            => "C",
    }.to_json

    result = PluginSpecHelper.run("apache2_module", {
      "name"         => "rewrite",
      "_environment" => env,
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("ENV-LANGUAGE=[inherited] ENV-LC_ALL=[C]")
  end

  # Real get_bin_path skips empty $PATH fields; `command -v` treats one
  # as the cwd. With an empty field first, apache2ctl in another PATH
  # dir, and the only a2enmod in the process cwd, real reports a2enmod
  # not found instead of running the cwd decoy (issue #2581).
  it "does not treat an empty PATH field as the current directory" do
    file = modules_path("apache2-empty-path-field.txt")
    write_modules_file(file, [" status_module (shared)"])

    ctl_dir = PluginSpecHelper.tmp_path("apache2-empty-path-ctl")
    Dir.mkdir_p(ctl_dir)
    File.write(File.join(ctl_dir, "apache2ctl"), File.read(File.join(fake_bin_dir, "apache2ctl")))
    File.chmod(File.join(ctl_dir, "apache2ctl"), 0o755)

    cwd_dir = PluginSpecHelper.tmp_path("apache2-empty-path-cwd")
    Dir.mkdir_p(cwd_dir)
    File.write(File.join(cwd_dir, "a2enmod"), "#!/bin/sh\necho 'cwd decoy ran'\nexit 0\n")
    File.chmod(File.join(cwd_dir, "a2enmod"), 0o755)

    result = PluginSpecHelper.run("apache2_module", {
      "name"         => "rewrite",
      "_environment" => %({"PATH": ":#{ctl_dir}:/usr/bin:/bin", "FAKE_MODULES_FILE": "#{file}"}),
    }, chdir: cwd_dir)

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("a2enmod not found. Perhaps this system does not use a2enmod to manage apache")
  end
end
