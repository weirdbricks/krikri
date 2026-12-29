require "../minitest_helper"
require "../../src/krikri/param_sentinels"
require "../../src/krikri/playbook_parser"
require "../../src/krikri/result_shape"
require "file_utils"
require "json"

# Parity coverage for the zypper pre-probe surface shared by
# plugins/zypper.cr and plugins/package.cr's zypper dispatch (issue #3214):
# community.general.zypper 12.5.0's argument validation, early refusals and
# unchanged/error result shapes. Every case runs without a SUSE repo or a
# real zypper binary.
module ZypperPackageParityFixtures
  extend self
  HIDDEN_PATH = "/nonexistent-krikri-zypper-path"

  def hidden_env : Hash(String, String)
    {"PATH" => HIDDEN_PATH}
  end

  # get_bin_path also searches the standard sbin dirs when present, so a
  # SUSE host cannot hide its real zypper behind PATH alone; skip like
  # test/integration/zypper_test.cr does instead of failing there.
  def skip_if_host_zypper_visible! : Nil
    %w[/sbin /usr/sbin /usr/local/sbin].each do |dir|
      next unless File::Info.executable?(File.join(dir, "zypper"))
      raise Minitest::Skip.new("#{dir}/zypper exists on this host, zypper cannot be hidden")
    end
  end

  def run_hidden(plugin : String, params : Hash(String, String)) : JSON::Any
    skip_if_host_zypper_visible!
    PluginSpecHelper.run(plugin, params, env: hidden_env)
  end

  def run_package(params : Hash(String, String)) : JSON::Any
    skip_if_host_zypper_visible!
    PluginSpecHelper.run("package", params.merge({"use" => "zypper"}), env: hidden_env)
  end

  def run_package_raw(params : Hash(String, JSON::Any)) : JSON::Any
    skip_if_host_zypper_visible!
    PluginSpecHelper.run_raw("package", params.merge({"use" => JSON::Any.new("zypper")}), env: hidden_env)
  end

  def parse_task(yaml : String) : Hash(String, String)
    playbook = Krikri::PlaybookParser.parse_string(yaml)
    playbook.plays[0].tasks[0].params
  end

  def with_fake_zypper(&)
    dir = PluginSpecHelper.tmp_path("fake-zypper-3214")
    Dir.mkdir_p(dir)
    binary = File.join(dir, "zypper")
    File.write(binary, "#!/bin/sh\nexit 0\n")
    File.chmod(binary, 0o755)
    yield "#{dir}:/usr/bin:/bin"
  ensure
    FileUtils.rm_r(dir) if dir
  end
end

describe "zypper/package dispatch parity (issue 3214)" do
  it "accepts every community.general.zypper 12.5.0 option and reaches the binary probe" do
    result = ZypperPackageParityFixtures.run_hidden("zypper", {
      "name"                  => "foo",
      "state"                 => "present",
      "type"                  => "package",
      "extra_args_precommand" => "--color=never",
      "disable_gpg_check"     => "true",
      "auto_import_keys"      => "false",
      "disable_recommends"    => "false",
      "force"                 => "false",
      "force_resolution"      => "false",
      "update_cache"          => "false",
      "oldpackage"            => "false",
      "extra_args"            => "--no-refresh",
      "allow_vendor_change"   => "false",
      "replacefiles"          => "false",
      "clean_deps"            => "false",
      "simple_errors"         => "false",
      "quiet"                 => "false",
      "skip_post_errors"      => "false",
    })
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_match(/\AFailed to find required executable "zypper" in paths: /)
  end

  it "rejects a non-boolean zypper option under its canonical name" do
    [
      "disable_gpg_check", "auto_import_keys", "disable_recommends", "force",
      "force_resolution", "update_cache", "oldpackage", "allow_vendor_change",
      "replacefiles", "clean_deps", "simple_errors", "quiet", "skip_post_errors",
    ].each do |option|
      result = ZypperPackageParityFixtures.run_hidden("zypper",
        {"name" => "foo", "state" => "present", option => "banana"})
      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_include("argument '#{option}' is of type str and we were unable to convert to bool: ")
    end
    alias_result = ZypperPackageParityFixtures.run_hidden("zypper",
      {"name" => "foo", "state" => "present", "refresh" => "banana"})
    alias_result["msg"].as_s.must_include("argument 'update_cache' is of type str")
  end

  it "accepts every state and type choice" do
    %w[absent installed latest present removed dist-upgrade].each do |state|
      result = ZypperPackageParityFixtures.run_hidden("zypper", {"name" => "*", "state" => state})
      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_match(/\AFailed to find required executable "zypper" in paths: /)
    end
    %w[package patch pattern product srcpackage application].each do |type|
      result = ZypperPackageParityFixtures.run_hidden("zypper",
        {"name" => "foo", "state" => "present", "type" => type})
      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_match(/\AFailed to find required executable "zypper" in paths: /)
    end
  end

  it "warns about spelled aliases only when the canonical option is also present" do
    pkg_only = ZypperPackageParityFixtures.run_hidden("zypper", {"pkg" => "foo", "state" => "present"})
    pkg_only.as_h.has_key?("warnings").must_equal(false)

    refresh_only = ZypperPackageParityFixtures.run_hidden("zypper",
      {"name" => "foo", "refresh" => "true", "state" => "present"})
    refresh_only.as_h.has_key?("warnings").must_equal(false)

    both_pkg = ZypperPackageParityFixtures.run_hidden("zypper",
      {"name" => "", "pkg" => "", "state" => "present"})
    both_pkg["warnings"].as_a.map(&.as_s).must_equal(["Both option name and its alias pkg are set."])

    both_refresh = ZypperPackageParityFixtures.run_hidden("zypper",
      {"name" => "foo", "update_cache" => "false", "refresh" => "true", "state" => "present"})
    both_refresh["warnings"].as_a.map(&.as_s).must_equal(["Both option update_cache and its alias refresh are set."])
  end

  it "treats a list whose member contains a comma as one name, and a dict member as text" do
    ZypperPackageParityFixtures.skip_if_host_zypper_visible!
    comma = PluginSpecHelper.run_raw("zypper", {
      "name"  => JSON::Any.new([JSON::Any.new("a,b")]),
      "state" => JSON::Any.new("present"),
    }, env: ZypperPackageParityFixtures.hidden_env)
    comma["failed"].as_bool.must_equal(true)
    comma["msg"].as_s.must_match(/\AFailed to find required executable "zypper" in paths: /)

    dict_member = PluginSpecHelper.run_raw("zypper", {
      "name"  => JSON::Any.new([JSON::Any.new({"a" => JSON::Any.new("b")})]),
      "state" => JSON::Any.new("present"),
    }, env: ZypperPackageParityFixtures.hidden_env)
    dict_member["failed"].as_bool.must_equal(true)
    dict_member["msg"].as_s.must_match(/\AFailed to find required executable "zypper" in paths: /)
  end

  it "parses zypper name lists as native containers" do
    ZypperPackageParityFixtures.skip_if_host_zypper_visible!
    empty = ZypperPackageParityFixtures.parse_task(<<-YAML)
      - hosts: all
        tasks:
          - zypper:
              name: []
              state: present
      YAML
    empty["name"].must_equal(Krikri::NON_STRING_PARAM_PREFIX + "[]")
    empty_result = PluginSpecHelper.run("zypper", empty, env: ZypperPackageParityFixtures.hidden_env)
    empty_result.as_h.has_key?("failed").must_equal(false)
    empty_result["changed"].as_bool.must_equal(false)
    empty_result["name"].as_a.must_equal([] of JSON::Any)

    literal = ZypperPackageParityFixtures.parse_task(<<-YAML)
      - hosts: all
        tasks:
          - zypper:
              name: "[]"
              state: present
      YAML
    literal["name"].must_equal(Krikri::QUOTED_STRING_PARAM_PREFIX + JSON::Any.new("[]").to_json)
    literal_result = PluginSpecHelper.run("zypper", literal, env: ZypperPackageParityFixtures.hidden_env)
    literal_result["failed"].as_bool.must_equal(true)
    literal_result["msg"].as_s.must_match(/\AFailed to find required executable "zypper" in paths: /)

    comma = ZypperPackageParityFixtures.parse_task(<<-YAML)
      - hosts: all
        tasks:
          - zypper:
              name: ["a,b"]
              state: present
      YAML
    comma["name"].must_equal(Krikri::NON_STRING_PARAM_PREFIX + ["a,b"].to_json)
  end

  it "emits the unchanged result in real module key order" do
    result = ZypperPackageParityFixtures.run_hidden("zypper", {"name" => "", "state" => "present"})
    result.as_h.keys.must_equal(["name", "state", "update_cache", "rc", "changed"])
    result["name"].as_a.must_equal([] of JSON::Any)
    result["state"].as_s.must_equal("present")
    result["update_cache"].as_bool.must_equal(false)
    result["rc"].as_i64.must_equal(0_i64)
    result["changed"].as_bool.must_equal(false)

    registered = result.as_h.dup
    Krikri::ResultShape.normalize_registered!(registered)
    registered.keys.must_equal(["changed", "failed", "rc", "name", "state", "update_cache"])
  end

  it "skips the refresh probe under check mode but runs it otherwise" do
    check = ZypperPackageParityFixtures.run_hidden("zypper",
      {"name" => "", "state" => "present", "update_cache" => "true", "_ansible_check_mode" => "true"})
    check.as_h.has_key?("failed").must_equal(false)
    check["update_cache"].as_bool.must_equal(true)
    check.as_h.keys.must_equal(["name", "state", "update_cache", "rc", "changed"])

    real = ZypperPackageParityFixtures.run_hidden("zypper",
      {"name" => "", "state" => "present", "update_cache" => "true"})
    real["failed"].as_bool.must_equal(true)
    real["msg"].as_s.must_match(/\AFailed to find required executable "zypper" in paths: /)
  end

  it "mirrors zypper's pre-probe refusals" do
    {
      {"name" => "foo", "state" => "dist-upgrade"}                   => "Can not dist-upgrade specific packages.",
      {"name" => "+foo", "state" => "absent"}                        => "Can not combine '+' prefix with state=remove/absent.",
      {"name" => "http://example.test/foo.rpm", "state" => "absent"} => "Can not remove via URL.",
      {"name" => "foo", "state" => "absent", "type" => "patch"}      => "Can not remove patches.",
      {"name" => "foo", "state" => "absent", "type" => "package"}    => nil,
    }.each do |params, message|
      result = ZypperPackageParityFixtures.run_hidden("zypper", params)
      result["failed"].as_bool.must_equal(true)
      if expected = message
        result["msg"].as_s.must_equal(expected)
      else
        result["msg"].as_s.must_match(/\AFailed to find required executable "zypper" in paths: /)
      end
    end

    absent_empty = ZypperPackageParityFixtures.run_hidden("zypper", {"name" => "", "state" => "absent"})
    absent_empty["msg"].as_s.must_match(/\AFailed to find required executable "zypper" in paths: /)
  end

  it "keeps the direct zypper post-probe answer while package reports its unsupported backend" do
    ZypperPackageParityFixtures.with_fake_zypper do |path|
      env = ZypperPackageParityFixtures.hidden_env.merge({"PATH" => path})
      direct = PluginSpecHelper.run("zypper", {"name" => "foo", "state" => "present"}, env: env)
      direct.as_h.has_key?("failed").must_equal(false)
      direct.as_h.keys.must_equal(["name", "state", "update_cache", "rc", "changed"])
      direct["name"].as_a.map(&.as_s).must_equal(["foo"])

      package = PluginSpecHelper.run("package", {"use" => "zypper", "name" => "foo", "state" => "present"}, env: env)
      package["failed"].as_bool.must_equal(true)
      package["msg"].as_s.must_equal("package manager 'zypper' is not supported by this engine")

      empty = PluginSpecHelper.run("package", {"use" => "zypper", "name" => "", "state" => "present"}, env: env)
      empty.as_h.has_key?("failed").must_equal(false)
      empty.as_h.keys.must_equal(["name", "state", "update_cache", "rc", "changed"])
    end
  end

  it "validates package use=zypper against the zypper argspec before probing" do
    missing = ZypperPackageParityFixtures.run_package({"state" => "present"})
    missing["failed"].as_bool.must_equal(true)
    missing["msg"].as_s.must_equal("missing required arguments: name")

    unsupported = ZypperPackageParityFixtures.run_package({"name" => "foo", "state" => "present", "bogus" => "1"})
    unsupported["failed"].as_bool.must_equal(true)
    unsupported["msg"].as_s.must_equal(
      "Unsupported parameters for (ansible.legacy.zypper) module: bogus. Supported parameters include: " \
      "allow_vendor_change, auto_import_keys, clean_deps, disable_gpg_check, disable_recommends, " \
      "extra_args, extra_args_precommand, force, force_resolution, name, oldpackage, quiet, " \
      "replacefiles, simple_errors, skip_post_errors, state, type, update_cache (pkg, refresh).")

    bad_state = ZypperPackageParityFixtures.run_package({"name" => "foo", "state" => "banana"})
    bad_state["msg"].as_s.must_equal(
      "value of state must be one of: absent, installed, latest, present, removed, dist-upgrade, got: banana")

    bad_bool = ZypperPackageParityFixtures.run_package({"name" => "foo", "quiet" => "banana"})
    bad_bool["msg"].as_s.must_include("argument 'quiet' is of type str and we were unable to convert to bool: ")

    # 13.4 added install_recommends (and its disable_recommends mutual
    # exclusion); 12.5.0 has no such option or mutually-exclusive group, so
    # it is an unsupported parameter here. Pinned to the release the module
    # port targets.
    version_pin = ZypperPackageParityFixtures.run_package(
      {"name" => "foo", "state" => "present", "install_recommends" => "true"})
    version_pin["msg"].as_s.starts_with?(
      "Unsupported parameters for (ansible.legacy.zypper) module: install_recommends. ").must_equal(true)
  end

  it "handles null, dict and list state/name shapes through package use=zypper" do
    null_name = ZypperPackageParityFixtures.run_package_raw(
      {"name" => JSON::Any.new(nil), "state" => JSON::Any.new("present")})
    null_name["failed"].as_bool.must_equal(true)
    null_name["msg"].as_s.must_equal(
      "argument 'name' is of type NoneType and we were unable to convert to list: " \
      "<class 'NoneType'> cannot be converted to a list")

    dict_name = ZypperPackageParityFixtures.run_package_raw(
      {"name" => JSON::Any.new({"a" => JSON::Any.new("b")}), "state" => JSON::Any.new("present")})
    dict_name["failed"].as_bool.must_equal(true)
    dict_name["msg"].as_s.must_equal(
      "argument 'name' is of type dict and we were unable to convert to list: " \
      "<class 'dict'> cannot be converted to a list")

    null_state = ZypperPackageParityFixtures.run_package_raw(
      {"name" => JSON::Any.new("foo"), "state" => JSON::Any.new(nil)})
    null_state["msg"].as_s.must_equal(
      "value of state must be one of: absent, installed, latest, present, removed, dist-upgrade, got: ")

    list_state = ZypperPackageParityFixtures.run_package_raw(
      {"name" => JSON::Any.new("foo"), "state" => JSON::Any.new([JSON::Any.new("present")])})
    list_state["msg"].as_s.must_equal(
      "value of state must be one of: absent, installed, latest, present, removed, dist-upgrade, got: ['present']")

    list_name = ZypperPackageParityFixtures.run_package_raw(
      {"name" => JSON::Any.new([JSON::Any.new("a,b")]), "state" => JSON::Any.new("present")})
    list_name["failed"].as_bool.must_equal(true)
    list_name["msg"].as_s.must_match(/\AFailed to find required executable "zypper" in paths: /)
  end

  it "accepts every zypper option through package use=zypper" do
    result = ZypperPackageParityFixtures.run_package({
      "name"                  => "foo",
      "state"                 => "present",
      "type"                  => "package",
      "extra_args_precommand" => "--color=never",
      "disable_gpg_check"     => "true",
      "auto_import_keys"      => "false",
      "disable_recommends"    => "false",
      "force"                 => "false",
      "force_resolution"      => "false",
      "update_cache"          => "false",
      "oldpackage"            => "false",
      "extra_args"            => "--no-refresh",
      "allow_vendor_change"   => "false",
      "replacefiles"          => "false",
      "clean_deps"            => "false",
      "simple_errors"         => "false",
      "quiet"                 => "false",
      "skip_post_errors"      => "false",
    })
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_match(/\AFailed to find required executable "zypper" in paths: /)
  end

  it "mirrors package use=zypper's pre-probe refusals and unchanged result" do
    missing = ZypperPackageParityFixtures.run_package({"name" => "foo", "state" => "present"})
    missing["msg"].as_s.must_match(/\AFailed to find required executable "zypper" in paths: /)

    empty = ZypperPackageParityFixtures.run_package({"name" => "", "state" => "present"})
    empty.as_h.has_key?("failed").must_equal(false)
    empty.as_h.keys.must_equal(["name", "state", "update_cache", "rc", "changed"])
    empty["name"].as_a.must_equal([] of JSON::Any)

    absent_empty = ZypperPackageParityFixtures.run_package({"name" => "", "state" => "absent"})
    absent_empty["msg"].as_s.must_match(/\AFailed to find required executable "zypper" in paths: /)

    {
      {"name" => "foo", "state" => "dist-upgrade"}                   => "Can not dist-upgrade specific packages.",
      {"name" => "+foo", "state" => "absent"}                        => "Can not combine '+' prefix with state=remove/absent.",
      {"name" => "http://example.test/foo.rpm", "state" => "absent"} => "Can not remove via URL.",
      {"name" => "foo", "state" => "absent", "type" => "patch"}      => "Can not remove patches.",
    }.each do |params, message|
      result = ZypperPackageParityFixtures.run_package(params)
      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal(message)
    end
  end

  it "parses package use=zypper list names and keeps both-spelled alias warnings" do
    parsed = ZypperPackageParityFixtures.parse_task(<<-YAML)
      - hosts: all
        tasks:
          - package:
              use: zypper
              name: []
              state: present
      YAML
    parsed["name"].must_equal(Krikri::NON_STRING_PARAM_PREFIX + "[]")
    result = PluginSpecHelper.run("package", parsed, env: ZypperPackageParityFixtures.hidden_env)
    result.as_h.has_key?("failed").must_equal(false)
    result["name"].as_a.must_equal([] of JSON::Any)

    both = ZypperPackageParityFixtures.run_package({"name" => "", "pkg" => "", "state" => "present"})
    both["warnings"].as_a.map(&.as_s).must_equal(["Both option name and its alias pkg are set."])
    both.as_h.keys.must_equal(["name", "state", "update_cache", "rc", "changed", "warnings"])
  end
end
