require "../minitest_helper"
require "file_utils"

# Issue #3137 full-parity regressions for plugins/deploy_helper.cr against
# community.general 12.5.0: defaults vs explicit empty/null values, release
# crashes, cleanup slice semantics, alias warnings, dangling symlinks and
# the file-common attributes pass.
describe "deploy_helper parity (issue 3137)" do
  private def root(name : String) : String
    File.join(PluginSpecHelper.tmp_path("deploy-parity-#{name}"), "root")
  end

  private def fake_bin(name : String, files : Hash(String, String)) : String
    dir = PluginSpecHelper.tmp_path("deploy-parity-bin-#{name}")
    FileUtils.mkdir_p(dir)
    files.each do |file, body|
      path = File.join(dir, file)
      File.write(path, body)
      File.chmod(path, 0o755)
    end
    dir
  end

  it "keeps explicit empty releases_path/current_path/unfinished_filename" do
    result = PluginSpecHelper.run("deploy_helper", {
      "path"                => root("empty-paths"),
      "release"             => "r1",
      "state"               => "query",
      "releases_path"       => "",
      "current_path"        => "",
      "unfinished_filename" => "",
    })
    fact = result["ansible_facts"]["deploy_helper"]
    path = root("empty-paths")
    fact["releases_path"].as_s.must_equal("#{path}/")
    fact["current_path"].as_s.must_equal("#{path}/")
    fact["new_release_path"].as_s.must_equal("#{path}/r1")
    fact["unfinished_filename"].as_s.must_equal("")
  end

  it "treats explicit null str/path options as empty strings, not defaults" do
    result = PluginSpecHelper.run("deploy_helper", {
      "path"                => root("null-paths"),
      "release"             => "r1",
      "state"               => "query",
      "releases_path"       => Krikri::NONE_SENTINEL,
      "current_path"        => Krikri::NONE_SENTINEL,
      "unfinished_filename" => Krikri::NONE_SENTINEL,
    })
    fact = result["ansible_facts"]["deploy_helper"]
    path = root("null-paths")
    fact["releases_path"].as_s.must_equal("#{path}/")
    fact["current_path"].as_s.must_equal("#{path}/")
    fact["unfinished_filename"].as_s.must_equal("")
  end

  it "crashes finalizing with a null or empty release" do
    [Krikri::NONE_SENTINEL, ""].each do |release|
      result = PluginSpecHelper.run("deploy_helper", {
        "path"    => root("rel-crash"),
        "state"   => "finalize",
        "release" => release,
      })
      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal(
        "Task failed: Module failed: expected str, bytes or os.PathLike object, not NoneType")
    end
  end

  it "crashes cleaning a missing releases directory, even in check mode" do
    [false, true].each do |check|
      params = {
        "path"  => root("clean-missing"),
        "state" => "clean",
      }
      params["_ansible_check_mode"] = "true" if check
      result = PluginSpecHelper.run("deploy_helper", params)
      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal(
        "Task failed: Module failed: [Errno 2] No such file or directory: '#{root("clean-missing")}/releases'")
    end
  end

  it "reports check-mode mode drift as changed" do
    dir = root("mode-check")
    FileUtils.mkdir_p(dir)
    File.chmod(dir, 0o700)
    result = PluginSpecHelper.run("deploy_helper", {
      "path"                => dir,
      "release"             => "r1",
      "mode"                => "0755",
      "_ansible_check_mode" => "true",
    })
    result["changed"].as_bool.must_equal(true)
    (File.info(dir).permissions.value & 0o777).must_equal(0o700)
  end

  it "applies chattr attributes and reports real's failure shape" do
    dir = root("attr-fail")
    FileUtils.mkdir_p(dir)
    marker = PluginSpecHelper.tmp_path("deploy-parity-bin-attr-invoked")
    bin = fake_bin("attr-fail", {
      "lsattr" => "#!/bin/sh\nprintf -- '---------------------- %s\\n' \"$2\"\n",
      "chattr" => "#!/bin/sh\ntouch '#{marker}'\nprintf 'out'\nprintf 'boom\\n' >&2\nexit 1\n",
    })
    result = PluginSpecHelper.run("deploy_helper", {
      "path"       => dir,
      "release"    => "r1",
      "attributes" => "+i",
    }, env: {"PATH" => "#{bin}:/usr/bin:/bin"})
    result["failed"].as_bool.must_equal(true)
    result["changed"].as_bool.must_equal(false)
    result["msg"].as_s.must_equal("chattr failed")
    result["details"].as_s.must_equal("Error while setting attributes: outboom\n")
    result["path"].as_s.must_equal(dir)
    File.exists?(marker).must_equal(true)
  end

  it "reports differing attributes as changed in check mode without running chattr" do
    dir = root("attr-check")
    FileUtils.mkdir_p("#{dir}/releases")
    FileUtils.mkdir_p("#{dir}/shared")
    invoked = PluginSpecHelper.tmp_path("deploy-parity-bin-attr-check-invoked")
    bin = fake_bin("attr-check", {
      "lsattr" => "#!/bin/sh\nprintf -- '---------------------- %s\\n' \"$2\"\n",
      "chattr" => "#!/bin/sh\ntouch '#{invoked}'\nexit 0\n",
    })
    result = PluginSpecHelper.run("deploy_helper", {
      "path"                => dir,
      "release"             => "r1",
      "attributes"          => "+i",
      "_ansible_check_mode" => "true",
    }, env: {"PATH" => "#{bin}:/usr/bin:/bin"})
    result["changed"].as_bool.must_equal(true)
    result.as_h.has_key?("failed").must_equal(false)
    File.exists?(invoked).must_equal(false)
  end

  it "warns and lets dest/attr overwrite path/attributes" do
    path = root("alias-path")
    dest = root("alias-dest")
    result = PluginSpecHelper.run("deploy_helper", {
      "path"       => path,
      "dest"       => dest,
      "release"    => "r1",
      "attributes" => "",
      "attr"       => "",
    })
    result["ansible_facts"]["deploy_helper"]["project_path"].as_s.must_equal(dest)
    result["warnings"].as_a.map(&.as_s).must_equal([
      "Both option path and its alias dest are set.",
      "Both option attributes and its alias attr are set.",
    ])
    File.directory?(dest).must_equal(true)
    File.exists?(path).must_equal(false)
  end

  it "accepted boolean keep_releases values drive cleanup like ints" do
    dir = root("keep-bool-true")
    FileUtils.mkdir_p("#{dir}/releases/old1")
    sleep 5.milliseconds
    FileUtils.mkdir_p("#{dir}/releases/old2")
    result = PluginSpecHelper.run("deploy_helper", {
      "path"          => dir,
      "state"         => "clean",
      "keep_releases" => Krikri::NON_STRING_PARAM_PREFIX + "true",
    })
    result["changed"].as_bool.must_equal(true)
    Dir.children("#{dir}/releases").must_equal(["old2"])
  end

  it "accepted boolean false keep_releases deletes every release" do
    dir = root("keep-bool-false")
    FileUtils.mkdir_p("#{dir}/releases/rel1")
    FileUtils.mkdir_p("#{dir}/releases/rel2")
    result = PluginSpecHelper.run("deploy_helper", {
      "path"          => dir,
      "state"         => "clean",
      "keep_releases" => Krikri::NON_STRING_PARAM_PREFIX + "false",
    })
    result["changed"].as_bool.must_equal(true)
    Dir.children("#{dir}/releases").must_equal([] of String)
  end

  it "negative keep_releases slices from the end and check mode counts it" do
    dir = root("keep-negative")
    FileUtils.mkdir_p("#{dir}/releases/old1")
    sleep 5.milliseconds
    FileUtils.mkdir_p("#{dir}/releases/old2")
    sleep 5.milliseconds
    FileUtils.mkdir_p("#{dir}/releases/old3")

    check = PluginSpecHelper.run("deploy_helper", {
      "path"                => dir,
      "state"               => "clean",
      "keep_releases"       => "-1",
      "_ansible_check_mode" => "true",
    })
    check["changed"].as_bool.must_equal(true)

    real = PluginSpecHelper.run("deploy_helper", {
      "path"          => dir,
      "state"         => "clean",
      "keep_releases" => "-1",
    })
    real["changed"].as_bool.must_equal(true)
    Dir.children("#{dir}/releases").sort.must_equal(["old2", "old3"])

    empty = root("keep-negative-empty")
    FileUtils.mkdir_p("#{empty}/releases")
    empty_check = PluginSpecHelper.run("deploy_helper", {
      "path"                => empty,
      "state"               => "clean",
      "keep_releases"       => "-1",
      "_ansible_check_mode" => "true",
    })
    empty_check["changed"].as_bool.must_equal(true)
  end

  it "rejects keep_releases null/list/dict with real's type wordings" do
    null = PluginSpecHelper.run_raw("deploy_helper", {
      "path"          => JSON::Any.new(root("kr-null")),
      "state"         => JSON::Any.new("query"),
      "release"       => JSON::Any.new("r1"),
      "keep_releases" => JSON::Any.new(nil),
    })
    null["msg"].as_s.must_equal(
      "argument 'keep_releases' is of type NoneType and we were unable to convert to int: " \
      "\"None\" cannot be converted to an int")

    list = PluginSpecHelper.run_raw("deploy_helper", {
      "path"          => JSON::Any.new(root("kr-list")),
      "state"         => JSON::Any.new("query"),
      "release"       => JSON::Any.new("r1"),
      "keep_releases" => JSON::Any.new([] of JSON::Any),
    })
    list["msg"].as_s.must_equal(
      "argument 'keep_releases' is of type list and we were unable to convert to int: " \
      "\"[]\" cannot be converted to an int")

    dict = PluginSpecHelper.run_raw("deploy_helper", {
      "path"          => JSON::Any.new(root("kr-dict")),
      "state"         => JSON::Any.new("query"),
      "release"       => JSON::Any.new("r1"),
      "keep_releases" => JSON::Any.new({"a" => JSON::Any.new(1_i64)}),
    })
    dict["msg"].as_s.must_equal(
      "argument 'keep_releases' is of type dict and we were unable to convert to int: " \
      "\"{'a': 1}\" cannot be converted to an int")
  end

  it "resolves a dangling current symlink to its missing target" do
    dir = root("dangling")
    FileUtils.mkdir_p("#{dir}/releases")
    target = "#{dir}/releases/missing"
    File.symlink(target, "#{dir}/current")
    result = PluginSpecHelper.run("deploy_helper", {
      "path"    => dir,
      "release" => "r1",
      "state"   => "query",
    })
    fact = result["ansible_facts"]["deploy_helper"]
    fact["previous_release"].as_s.must_equal("missing")
    fact["previous_release_path"].as_s.must_equal(target)
  end

  it "crashes finalize over a regular current file with os.symlink's wording" do
    dir = root("link-file")
    FileUtils.mkdir_p(dir)
    File.write("#{dir}/current", "x\n")
    result = PluginSpecHelper.run("deploy_helper", {
      "path"    => dir,
      "release" => "r2",
      "state"   => "finalize",
      "clean"   => "false",
    })
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal(
      "Task failed: Module failed: [Errno 17] File exists: " \
      "'#{dir}/releases/r2' -> '#{dir}/current'")
  end
end
