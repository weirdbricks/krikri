require "../minitest_helper"

# All of these specs write into a throwaway sudoers_path: directory in
# spec/tmp rather than the real /etc/sudoers.d - fully safe to run
# repeatedly and without root.

# The classic suite pre-created a shared spec/tmp in before_suite; the
# minitest suite gives every test its own tmp_path subtree instead.
private def tmp_path(name : String) : String
  PluginSpecHelper.tmp_path(name)
end

describe "sudoers plugin" do
  it "writes a rule file for a user with default options" do
    dir = tmp_path("sudoers-basic")
    `rm -rf #{dir}`
    Dir.mkdir_p(dir)

    result = PluginSpecHelper.run("sudoers", {"name" => "allow-backup", "user" => "backup", "commands" => "/usr/local/bin/backup", "sudoers_path" => dir, "validation" => "absent"})

    result["changed"].as_bool.must_equal(true)
    file = File.join(dir, "allow-backup")
    File.exists?(file).must_equal(true)
    File.read(file).must_equal("backup ALL=NOPASSWD: /usr/local/bin/backup\n")
    (File.info(file).permissions.value & 0o777).must_equal(0o440)
  end

  it "is idempotent on a second identical run" do
    dir = tmp_path("sudoers-idempotent")
    `rm -rf #{dir}`
    Dir.mkdir_p(dir)
    PluginSpecHelper.run("sudoers", {"name" => "allow-backup", "user" => "backup", "commands" => "/usr/local/bin/backup", "sudoers_path" => dir, "validation" => "absent"})

    result = PluginSpecHelper.run("sudoers", {"name" => "allow-backup", "user" => "backup", "commands" => "/usr/local/bin/backup", "sudoers_path" => dir, "validation" => "absent"})

    result["changed"].as_bool.must_equal(false)
  end

  it "supports group:, host:, runas:, and multiple commands" do
    dir = tmp_path("sudoers-full")
    `rm -rf #{dir}`
    Dir.mkdir_p(dir)

    result = PluginSpecHelper.run("sudoers", {
      "name"         => "alice-service",
      "group"        => "sudoers-fullgrp",
      "host"         => "webserver",
      "runas"        => "root",
      "commands"     => %(["/bin/systemctl restart my-service", "/bin/systemctl reload my-service"]),
      "nopassword"   => "false",
      "setenv"       => "true",
      "noexec"       => "true",
      "sudoers_path" => dir,
      "validation"   => "absent",
    })

    result["changed"].as_bool.must_equal(true)
    content = File.read(File.join(dir, "alice-service"))
    content.must_equal("%sudoers-fullgrp webserver=(root)NOEXEC:SETENV: /bin/systemctl restart my-service, /bin/systemctl reload my-service\n")
  end

  it "removes a rule file with state: absent" do
    dir = tmp_path("sudoers-absent")
    `rm -rf #{dir}`
    Dir.mkdir_p(dir)
    PluginSpecHelper.run("sudoers", {"name" => "allow-backup", "user" => "backup", "commands" => "/usr/local/bin/backup", "sudoers_path" => dir, "validation" => "absent"})

    result = PluginSpecHelper.run("sudoers", {"name" => "allow-backup", "state" => "absent", "sudoers_path" => dir})

    result["changed"].as_bool.must_equal(true)
    File.exists?(File.join(dir, "allow-backup")).must_equal(false)
  end

  it "reports no change when removing an already-absent rule" do
    dir = tmp_path("sudoers-absent-noop")
    `rm -rf #{dir}`
    Dir.mkdir_p(dir)

    result = PluginSpecHelper.run("sudoers", {"name" => "allow-backup", "state" => "absent", "sudoers_path" => dir})

    result["changed"].as_bool.must_equal(false)
  end

  it "does not write in check mode" do
    dir = tmp_path("sudoers-check-mode")
    `rm -rf #{dir}`

    result = PluginSpecHelper.run("sudoers", {"name" => "allow-backup", "user" => "backup", "commands" => "/usr/local/bin/backup", "sudoers_path" => dir, "validation" => "absent", "_ansible_check_mode" => "true"})

    result["changed"].as_bool.must_equal(true)
    File.exists?(File.join(dir, "allow-backup")).must_equal(false)
  end

  it "fails when neither user nor group is given" do
    dir = tmp_path("sudoers-missing-owner")
    `rm -rf #{dir}`

    result = PluginSpecHelper.run("sudoers", {"name" => "allow-backup", "commands" => "/usr/local/bin/backup", "sudoers_path" => dir, "validation" => "absent"})

    result["failed"].as_bool.must_equal(true)
  end

  # community.general's sudoers has no required user/group check: with
  # neither set, its content() dereferences an unbound Python local
  # (live-verified against ansible-core 2.19.11 + community.general), so
  # the failure message is the crash text, not a validation error.
  it "matches ansible's unbound-owner crash when neither user nor group is given" do
    dir = tmp_path("sudoers-unbound-owner")
    `rm -rf #{dir}`
    Dir.mkdir_p(dir)

    result = PluginSpecHelper.run("sudoers", {"name" => "allow-backup", "commands" => "/usr/local/bin/backup", "sudoers_path" => dir, "validation" => "absent"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("cannot access local variable 'owner' where it is not associated with a value")
  end

  it "reports the open() error before content() when the destination directory is missing" do
    dir = tmp_path("sudoers-unbound-missing-dir")
    `rm -rf #{dir}`

    result = PluginSpecHelper.run("sudoers", {"name" => "allow-backup", "commands" => "/usr/local/bin/backup", "sudoers_path" => dir, "validation" => "absent"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("[Errno 2] No such file or directory: '#{File.join(dir, "allow-backup")}'")
  end

  it "validates the generated rule via visudo when validation: detect (the default)" do
    dir = tmp_path("sudoers-validate")
    `rm -rf #{dir}`
    Dir.mkdir_p(dir)

    result = PluginSpecHelper.run("sudoers", {"name" => "allow-backup", "user" => "backup", "commands" => "/usr/local/bin/backup", "sudoers_path" => dir})

    result["changed"].as_bool.must_equal(true)
    File.exists?(File.join(dir, "allow-backup")).must_equal(true)
  end

  it "fails validation for a rule that produces invalid sudoers syntax" do
    dir = tmp_path("sudoers-validate-fail")
    `rm -rf #{dir}`

    result = PluginSpecHelper.run("sudoers", {"name" => "bad-rule", "user" => "back\nup", "commands" => "/usr/local/bin/backup", "sudoers_path" => dir})

    result["failed"].as_bool.must_equal(true)
    File.exists?(File.join(dir, "bad-rule")).must_equal(false)
  end

  # Real fail_json passes the raw visudo streams as kwargs (stdout=, stderr=)
  # and the action plugin appends the derived *_lines pair, so a
  # validation-failure result carries all four keys - not just msg (issue
  # #747's missing "stderr").
  it "carries stdout/stderr and their *_lines on a visudo validation failure" do
    dir = tmp_path("sudoers-validate-stderr")
    `rm -rf #{dir}`

    result = PluginSpecHelper.run("sudoers", {"name" => "jalhdl", "user" => "cekunf", "runas" => "jnpbht", "setenv" => "true", "commands" => %(["kmbvep", "asoftz"]), "sudoers_path" => dir})

    result["failed"].as_bool.must_equal(true)
    result["stdout"].as_s.must_equal("")
    result["stdout_lines"].as_a.must_equal([] of JSON::Any)
    stderr = result["stderr"].as_s
    (stderr.size > 0).must_equal(true)
    result["stderr_lines"].as_a.map(&.as_s).must_equal(stderr.split("\n").reject(&.empty?))
    result["msg"].as_s.must_equal("Failed to validate sudoers rule:\n#{stderr}")
  end

  it "fails when commands is missing for state: present" do
    dir = tmp_path("sudoers-missing-commands")
    `rm -rf #{dir}`

    result = PluginSpecHelper.run("sudoers", {"name" => "allow-backup", "user" => "backup", "sudoers_path" => dir, "validation" => "absent"})

    result["failed"].as_bool.must_equal(true)
  end

  # AnsibleModule setup surface (podman-diff sudoers_edge_cases):
  # mutually exclusive -> required -> types -> choices -> required_if
  # -> unsupported, all before any plugin logic runs.

  it "fails when both user and group are given (mutually exclusive, even for state: absent)" do
    dir = tmp_path("sudoers-mutually-exclusive")
    `rm -rf #{dir}`
    Dir.mkdir_p(dir)

    result = PluginSpecHelper.run("sudoers", {"name" => "rule", "user" => "testu", "group" => "testg", "commands" => "ALL", "sudoers_path" => dir, "validation" => "absent"})

    result["failed"].as_bool.must_equal(true)
    File.exists?(File.join(dir, "rule")).must_equal(false)

    result = PluginSpecHelper.run("sudoers", {"name" => "rule", "state" => "absent", "user" => "testu", "group" => "testg", "sudoers_path" => dir})

    result["failed"].as_bool.must_equal(true)
  end

  it "fails on invalid state/validation choices" do
    dir = tmp_path("sudoers-choices")
    `rm -rf #{dir}`

    result = PluginSpecHelper.run("sudoers", {"name" => "rule", "user" => "testu", "commands" => "ALL", "state" => "bogus", "sudoers_path" => dir, "validation" => "absent"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("value of state must be one of: present, absent, got: bogus")

    result = PluginSpecHelper.run("sudoers", {"name" => "rule", "user" => "testu", "commands" => "ALL", "validation" => "bogus", "sudoers_path" => dir})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("value of validation must be one of: absent, detect, required, got: bogus")
  end

  it "fails on unsupported parameters in the real UnsupportedError format" do
    dir = tmp_path("sudoers-unsupported")
    `rm -rf #{dir}`

    result = PluginSpecHelper.run("sudoers", {"name" => "rule", "user" => "testu", "commands" => "ALL", "bogus" => "1", "sudoers_path" => dir, "validation" => "absent"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Unsupported parameters for (community.general.sudoers) module: bogus. Supported parameters include: commands, group, host, name, noexec, nopassword, runas, setenv, state, sudoers_path, user, validation.")
  end

  it "fails the write when sudoers_path does not exist (no dir auto-creation)" do
    dir = tmp_path("sudoers-missing-dir/nope")
    `rm -rf #{dir}`

    result = PluginSpecHelper.run("sudoers", {"name" => "rule", "user" => "testu", "commands" => "ALL", "sudoers_path" => dir, "validation" => "absent"})

    result["failed"].as_bool.must_equal(true)
    result["changed"].as_bool.must_equal(false)
    File.exists?(dir).must_equal(false)
  end

  it "accepts an empty commands list (required_if only fails a MISSING key) and writes the trailing-space content" do
    dir = tmp_path("sudoers-empty-commands")
    `rm -rf #{dir}`
    Dir.mkdir_p(dir)

    result = PluginSpecHelper.run("sudoers", {"name" => "rule", "user" => "testu", "commands" => "[]", "sudoers_path" => dir, "validation" => "absent"})

    result["changed"].as_bool.must_equal(true)
    File.read(File.join(dir, "rule")).must_equal("testu ALL=NOPASSWD: \n")
  end

  it "comma-splits a string commands value without stripping elements" do
    dir = tmp_path("sudoers-no-strip")
    `rm -rf #{dir}`
    Dir.mkdir_p(dir)

    result = PluginSpecHelper.run("sudoers", {"name" => "rule", "user" => "testu", "commands" => "cmd1, cmd2", "sudoers_path" => dir, "validation" => "absent"})

    result["changed"].as_bool.must_equal(true)
    File.read(File.join(dir, "rule")).must_equal("testu ALL=NOPASSWD: cmd1,  cmd2\n")
  end

  it "rejects the 13.1.0 defaults parameter as unsupported in 12.5.0" do
    dir = tmp_path("sudoers-defaults")
    `rm -rf #{dir}`
    Dir.mkdir_p(dir)

    result = PluginSpecHelper.run("sudoers", {"name" => "rule", "user" => "testu", "commands" => "ALL", "defaults" => %(["!targetpw"]), "sudoers_path" => dir, "validation" => "absent"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Unsupported parameters for (community.general.sudoers) module: defaults. Supported parameters include: commands, group, host, name, noexec, nopassword, runas, setenv, state, sudoers_path, user, validation.")
  end

  it "reports only changed on a successful write" do
    dir = tmp_path("sudoers-changed-only")
    `rm -rf #{dir}`
    Dir.mkdir_p(dir)

    result = PluginSpecHelper.run("sudoers", {"name" => "rule", "user" => "testu", "commands" => "ALL", "sudoers_path" => dir, "validation" => "absent"})

    result["changed"].as_bool.must_equal(true)
    result.as_h.has_key?("msg").must_equal(false)
  end

  it "does not build content in check mode when the destination is missing and validation is absent" do
    dir = tmp_path("sudoers-check-missing-no-owner")
    `rm -rf #{dir}`
    Dir.mkdir_p(dir)

    result = PluginSpecHelper.run("sudoers", {"name" => "rule", "commands" => "ALL", "sudoers_path" => dir, "validation" => "absent", "_ansible_check_mode" => "true"})

    result["changed"].as_bool.must_equal(true)
    result["failed"]?.try(&.as_bool).must_be_nil
    File.exists?(File.join(dir, "rule")).must_equal(false)
  end

  it "joins an absolute name the way os.path.join does, discarding sudoers_path" do
    dir = tmp_path("sudoers-abs-base")
    absolute = tmp_path("sudoers-abs-target")
    `rm -rf #{dir} #{absolute}`
    Dir.mkdir_p(dir)

    result = PluginSpecHelper.run("sudoers", {"name" => absolute, "user" => "testu", "commands" => "ALL", "sudoers_path" => dir, "validation" => "absent"})

    result["changed"].as_bool.must_equal(true)
    File.exists?(absolute).must_equal(true)
    File.read(absolute).must_equal("testu ALL=NOPASSWD: ALL\n")
    File.exists?(File.join(dir, absolute)).must_equal(false)
  end

  it "keeps commas inside list commands instead of splitting them" do
    dir = tmp_path("sudoers-list-comma")
    `rm -rf #{dir}`
    Dir.mkdir_p(dir)

    result = PluginSpecHelper.run("sudoers", {"name" => "rule", "user" => "testu", "commands" => %(["/bin/echo a,b", "/bin/ls"]), "sudoers_path" => dir, "validation" => "absent"})

    result["changed"].as_bool.must_equal(true)
    File.read(File.join(dir, "rule")).must_equal("testu ALL=NOPASSWD: /bin/echo a,b, /bin/ls\n")
  end

  it "reproduces the null commands join error" do
    dir = tmp_path("sudoers-null-commands")
    `rm -rf #{dir}`
    Dir.mkdir_p(dir)

    result = PluginSpecHelper.run("sudoers", {"name" => "rule", "user" => "testu", "commands" => "__crystal_ansible_none__", "sudoers_path" => dir, "validation" => "absent"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("can only join an iterable")
  end
end
