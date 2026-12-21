require "../minitest_helper"
require "file_utils"

private SEFCONTEXT_FIXTURE = File.expand_path("../fixtures/divergence/3152-sefcontext-full-audit", __DIR__)

# Drives plugins/sefcontext.cr against the corpus case's fake seobject
# store: fakebin/semanage edits the JSON state the real module's
# fakelib/seobject.py also edits, so these tests pin the native CLI
# plugin's result shapes, diffs, idempotency and failure wording without
# needing host SELinux.
private def sefcontext_env(scratch : String, db : String, extra : Hash(String, String) = {} of String => String) : Hash(String, String)
  python = File.join(scratch, "python3.13")
  File.write(python, "#!/bin/sh\ncase \"$*\" in *sys.executable*) echo /usr/bin/python3.13 ;; esac\nexit 0\n")
  File.chmod(python, 0o755)
  {
    "PATH"                 => "#{scratch}:#{SEFCONTEXT_FIXTURE}/fakebin:/nonexistent-sefcontext-behavior",
    "PYTHONPATH"           => "#{SEFCONTEXT_FIXTURE}/fakelib",
    "FAKE_SEMANAGE_DB"     => db,
    "FAKE_SELINUX_ENABLED" => "1",
  }.merge(extra)
end

describe "sefcontext plugin behavior (fake seobject store)" do
  it "reports the module's full result field set on add, idempotent rerun and check-mode diff" do
    scratch = PluginSpecHelper.tmp_path("sefcontext-shapes")
    Dir.mkdir_p(scratch)
    db = File.join(scratch, "state.json")
    File.write(db, %({"fcontexts": [], "equivalences": {}}))
    env = sefcontext_env(scratch, db)

    added = PluginSpecHelper.run("sefcontext",
      {"target" => "/srv/app(/.*)?", "setype" => "httpd_t", "ignore_selinux_state" => "true"},
      env: env)
    added.as_h.keys.must_equal(
      ["changed", "seuser", "serange", "target", "ftype", "setype", "substitute", "state"])
    added["changed"].as_bool.must_equal(true)
    added["seuser"].as_s.must_equal("system_u")
    added["serange"].as_s.must_equal("s0")
    added["target"].as_s.must_equal("/srv/app(/.*)?")
    added["ftype"].as_s.must_equal("a")
    added["setype"].as_s.must_equal("httpd_t")
    added["substitute"].raw.must_be_nil
    added["state"].as_s.must_equal("present")

    repeat = PluginSpecHelper.run("sefcontext",
      {"target" => "/srv/app(/.*)?", "setype" => "httpd_t", "ignore_selinux_state" => "true"},
      env: env)
    repeat.as_h.keys.must_equal(
      ["changed", "seuser", "serange", "target", "ftype", "setype", "substitute", "state"])
    repeat["changed"].as_bool.must_equal(false)

    diff = PluginSpecHelper.run("sefcontext",
      {"target" => "/srv/sub", "substitute" => "/var/sub", "ignore_selinux_state" => "true",
       "_ansible_check_mode" => "true", "_ansible_diff" => "true"},
      env: env)
    diff["changed"].as_bool.must_equal(true)
    diff["seuser"].raw.must_be_nil
    diff["serange"].raw.must_be_nil
    diff["setype"].raw.must_be_nil
    diff["substitute"].as_s.must_equal("/var/sub")
    diff["diff"]["prepared"].as_s.must_equal(
      "# Addition to semanage file context path substitutions\n+/srv/sub = /var/sub\n")
  end

  it "preserves an MLS range while modifying an existing mapping" do
    scratch = PluginSpecHelper.tmp_path("sefcontext-mls")
    Dir.mkdir_p(scratch)
    db = File.join(scratch, "state.json")
    File.write(db, %({"fcontexts": [{"target": "/mls", "ftype": "d", "context": "user_u:object_r:mls_t:s0:c1"}], "equivalences": {}}))
    env = sefcontext_env(scratch, db)

    result = PluginSpecHelper.run("sefcontext",
      {"target" => "/mls", "ftype" => "d", "setype" => "mls_t", "ignore_selinux_state" => "true"},
      env: env)

    result["changed"].as_bool.must_equal(false)
    result["seuser"].as_s.must_equal("user_u")
    result["serange"].as_s.must_equal("s0:c1")

    changed = PluginSpecHelper.run("sefcontext",
      {"target" => "/mls", "ftype" => "d", "setype" => "new_mls_t", "ignore_selinux_state" => "true",
       "_ansible_diff" => "true"},
      env: env)
    changed["changed"].as_bool.must_equal(true)
    changed["diff"]["prepared"].as_s.must_equal(
      "# Change to semanage file context mappings\n" \
      "-/mls      d      user_u:object_r:mls_t:s0:c1\n" \
      "+/mls      d      user_u:object_r:new_mls_t:s0:c1\n")
  end

  it "deletes both a mapping and its path substitution with one combined diff" do
    scratch = PluginSpecHelper.tmp_path("sefcontext-delete-both")
    Dir.mkdir_p(scratch)
    db = File.join(scratch, "state.json")
    File.write(db, %({"fcontexts": [{"target": "/both", "ftype": "a", "context": "system_u:object_r:both_t:s0"}], "equivalences": {"/both": "/other"}}))
    env = sefcontext_env(scratch, db)

    checked = PluginSpecHelper.run("sefcontext",
      {"target" => "/both", "state" => "absent", "ignore_selinux_state" => "true",
       "_ansible_check_mode" => "true", "_ansible_diff" => "true"},
      env: env)
    checked["changed"].as_bool.must_equal(true)
    checked["setype"].raw.must_be_nil
    checked["substitute"].raw.must_be_nil
    checked["diff"]["prepared"].as_s.must_equal(
      "# Deletion to semanage file context mappings\n" \
      "-/both      a      system_u:object_r:both_t:s0\n" \
      "# Deletion to semanage file context path substitutions\n" \
      "-/both = /other\n")

    deleted = PluginSpecHelper.run("sefcontext",
      {"target" => "/both", "state" => "absent", "ignore_selinux_state" => "true"},
      env: env)
    deleted["changed"].as_bool.must_equal(true)
    state = JSON.parse(File.read(db))
    state["fcontexts"].as_a.must_be_empty
    state["equivalences"].as_h.must_be_empty

    again = PluginSpecHelper.run("sefcontext",
      {"target" => "/both", "state" => "absent", "ignore_selinux_state" => "true"},
      env: env)
    again["changed"].as_bool.must_equal(false)
  end

  it "formats a policy error as RuntimeError with a trailing newline" do
    scratch = PluginSpecHelper.tmp_path("sefcontext-error")
    Dir.mkdir_p(scratch)
    db = File.join(scratch, "state.json")
    File.write(db, %({"fcontexts": [], "equivalences": {}}))
    env = sefcontext_env(scratch, db, {"FAKE_SEMANAGE_ERROR" => "policy store busy"})

    result = PluginSpecHelper.run("sefcontext",
      {"target" => "/x", "state" => "absent", "ignore_selinux_state" => "true"},
      env: env)

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("RuntimeError: policy store busy\n")
  end

  it "passes -N to mutating semanage commands only when reload is false" do
    scratch = PluginSpecHelper.tmp_path("sefcontext-reload")
    Dir.mkdir_p(scratch)
    db = File.join(scratch, "state.json")
    log = File.join(scratch, "semanage.log")
    File.write(db, %({"fcontexts": [], "equivalences": {}}))
    env = sefcontext_env(scratch, db, {"FAKE_SEMANAGE_LOG" => log})

    PluginSpecHelper.run("sefcontext",
      {"target" => "/noreload", "setype" => "nr_t", "ignore_selinux_state" => "true", "reload" => "false"},
      env: env)
    PluginSpecHelper.run("sefcontext",
      {"target" => "/reload", "setype" => "r_t", "ignore_selinux_state" => "true"},
      env: env)

    lines = File.read_lines(log)
    lines.any? { |line| line.starts_with?("fcontext -N -a -t nr_t -s system_u -r s0 /noreload") }.must_equal(true, lines.join("\n"))
    lines.any? { |line| line == "fcontext -a -t r_t -s system_u -r s0 /reload" }.must_equal(true, lines.join("\n"))
  end

  it "treats a <<None>> mapping as absent like seobject's None record" do
    scratch = PluginSpecHelper.tmp_path("sefcontext-none")
    Dir.mkdir_p(scratch)
    db = File.join(scratch, "state.json")
    File.write(db, %({"fcontexts": [{"target": "/none", "ftype": "a", "context": "<<None>>"}], "equivalences": {}}))
    env = sefcontext_env(scratch, db)

    absent = PluginSpecHelper.run("sefcontext",
      {"target" => "/none", "state" => "absent", "ignore_selinux_state" => "true"},
      env: env)
    absent["changed"].as_bool.must_equal(false)

    added = PluginSpecHelper.run("sefcontext",
      {"target" => "/none", "setype" => "none_t", "ignore_selinux_state" => "true"},
      env: env)
    added["changed"].as_bool.must_equal(true)
    added["seuser"].as_s.must_equal("system_u")
    added["serange"].as_s.must_equal("s0")
  end

  it "fails with SELinux's disabled wording when ignore_selinux_state is false" do
    scratch = PluginSpecHelper.tmp_path("sefcontext-disabled")
    Dir.mkdir_p(scratch)
    db = File.join(scratch, "state.json")
    File.write(db, %({"fcontexts": [], "equivalences": {}}))
    env = sefcontext_env(scratch, db, {"FAKE_SELINUX_ENABLED" => "0"})

    result = PluginSpecHelper.run("sefcontext",
      {"target" => "/x", "setype" => "x_t"}, env: env)

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("SELinux is disabled on this host.")
  end
end
