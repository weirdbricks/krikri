require "../minitest_helper"
require "file_utils"
require "json"
require "../../src/krikri/base_plugin"
require "../../src/krikri/playbook_parser"

# Issue #3207: byte-for-byte parity audit of yum_repository against
# ansible-core 2.21.6. Each test pins one divergence found in the audit.
private def yum3207_native(value : JSON::Any?, label : String) : JSON::Any
  raise "#{label} missing native wire marker" unless value
  value
end

private def yum3207_repo_dir : String
  dir = PluginSpecHelper.tmp_path("repos")
  Dir.mkdir_p(dir)
  dir
end

private def yum3207_repo_path(name : String) : String
  File.join(yum3207_repo_dir, "#{name}.repo")
end

private class Yum3207ChmodHarness
  include Krikri::PluginHelpers::FileAttrs

  def apply_mode_for_test(path : String, mode : String, check_mode : Bool)
    apply_mode(path, mode, check_mode)
  end

  def add_path_info(result : Krikri::PluginResult, path : String) : Nil
  end

  def resolve_symbolic_mode(current : Int32, mode : String) : Int32
    0
  end
end

describe "yum_repository byte parity (issue 3207)" do
  it "marks literal yum_repository list and no_log containers natively on the wire" do
    playbook = Krikri::PlaybookParser.parse_string(<<-YAML)
      - hosts: localhost
        gather_facts: false
        tasks:
          - ansible.builtin.yum_repository:
              name: r
              description: d
              baseurl: ["https://a,b", "https://c"]
              gpgkey: []
              exclude: [a, b]
              includepkgs: "x,y"
              password: [p1, p2]
              proxy_password: {k: v}
              priority: 10
          - ansible.builtin.yum_repository:
              name: r2
              description: d
              baseurl: "[]"
      YAML
    task = playbook.plays[0].tasks[0]
    baseurl = yum3207_native(Krikri.non_string_scalar(task.params["baseurl"]), "baseurl")
    baseurl.as_a.map(&.as_s).must_equal(["https://a,b", "https://c"])
    gpgkey = yum3207_native(Krikri.non_string_scalar(task.params["gpgkey"]), "gpgkey")
    gpgkey.as_a.must_be_empty
    exclude = yum3207_native(Krikri.non_string_scalar(task.params["exclude"]), "exclude")
    exclude.as_a.map(&.as_s).must_equal(["a", "b"])
    Krikri.non_string_scalar(task.params["includepkgs"]).must_be_nil
    task.params["includepkgs"].must_equal("x,y")
    password = yum3207_native(Krikri.non_string_scalar(task.params["password"]), "password")
    password.as_a.map(&.as_s).must_equal(["p1", "p2"])
    proxy = yum3207_native(Krikri.non_string_scalar(task.params["proxy_password"]), "proxy_password")
    proxy.as_h["k"].as_s.must_equal("v")
    priority = yum3207_native(Krikri.non_string_scalar(task.params["priority"]), "priority")
    priority.as_i64.must_equal(10)

    Krikri.non_string_scalar(playbook.plays[0].tasks[1].params["baseurl"]).must_be_nil
    playbook.plays[0].tasks[1].params["baseurl"].must_equal(Krikri::QUOTED_STRING_PARAM_PREFIX + JSON::Any.new("[]").to_json)
  end

  it "preserves comma members, empty lists and nested members of native list params" do
    result = PluginSpecHelper.run_raw("yum_repository", {
      "name"        => JSON::Any.new("natlist"),
      "description" => JSON::Any.new("d"),
      "baseurl"     => JSON::Any.new([JSON::Any.new("https://a.invalid/x,y"), JSON::Any.new("https://b.invalid/")]),
      "gpgkey"      => JSON::Any.new([JSON::Any.new("https://k1.invalid/"), JSON::Any.new("https://k2.invalid/")]),
      "exclude"     => JSON::Any.new([JSON::Any.new("a,b"), JSON::Any.new("c")]),
      "includepkgs" => JSON::Any.new([JSON::Any.new("d,e"), JSON::Any.new("f")]),
      "reposdir"    => JSON::Any.new(yum3207_repo_dir),
    })
    result["changed"].as_bool.must_equal(true)
    File.read(yum3207_repo_path("natlist")).must_equal(
      "[natlist]\n" \
      "baseurl = https://a.invalid/x,y\n\thttps://b.invalid/\n" \
      "exclude = a,b c\n" \
      "gpgkey = https://k1.invalid/\n\thttps://k2.invalid/\n" \
      "includepkgs = d,e f\n" \
      "name = d\n\n")

    PluginSpecHelper.run_raw("yum_repository", {
      "name"        => JSON::Any.new("natempty"),
      "description" => JSON::Any.new("d"),
      "baseurl"     => JSON::Any.new([] of JSON::Any),
      "gpgkey"      => JSON::Any.new([] of JSON::Any),
      "exclude"     => JSON::Any.new([] of JSON::Any),
      "includepkgs" => JSON::Any.new("[]"),
      "reposdir"    => JSON::Any.new(yum3207_repo_dir),
    })
    File.read(yum3207_repo_path("natempty")).must_equal(
      "[natempty]\nbaseurl = \nexclude = \ngpgkey = \nincludepkgs = []\nname = d\n\n")

    PluginSpecHelper.run_raw("yum_repository", {
      "name"        => JSON::Any.new("natnested"),
      "description" => JSON::Any.new("d"),
      "baseurl"     => JSON::Any.new([JSON::Any.new([JSON::Any.new("a")]), JSON::Any.new(123), JSON::Any.new(true), JSON::Any.new(nil)]),
      "reposdir"    => JSON::Any.new(yum3207_repo_dir),
    })
    File.read(yum3207_repo_path("natnested")).must_include(
      "baseurl = ['a']\n\t123\n\tTrue\n\t\n")
  end

  it "attaches structured deprecations entries in add()'s sorted param order" do
    result = PluginSpecHelper.run("yum_repository", {
      "name"         => "depstruct",
      "description"  => "d",
      "baseurl"      => "https://example.com",
      "http_caching" => "packages",
      "async"        => "true",
      "reposdir"     => yum3207_repo_dir,
    })

    entries = result["deprecations"].as_a
    entries.map { |entry| entry.as_h.keys }.must_equal([
      %w[msg collection_name version deprecator],
      %w[msg collection_name version deprecator],
    ])
    entries[0]["msg"].as_s.must_equal("'async' parameter is deprecated as it has been removed on systems supported by ansible-core")
    entries[0]["collection_name"].as_s.must_equal("ansible.builtin")
    entries[0]["version"].as_s.must_equal("2.22")
    entries[0]["deprecator"].as_h.keys.must_equal(%w[resolved_name type])
    entries[0]["deprecator"]["resolved_name"].as_s.must_equal("ansible.builtin.yum_repository")
    entries[0]["deprecator"]["type"].as_s.must_equal("module")
    entries[1]["msg"].as_s.must_equal(
      "'http_caching' parameter is deprecated as it has no effect with dnf as an underlying package manager.")

    result["_ansible_core_deprecations"].as_a.map(&.as_s).must_equal([
      "'async' parameter is deprecated as it has been removed on systems supported by ansible-core. " \
      "This feature will be removed from module 'yum_repository' in ansible-core version 2.22.",
      "'http_caching' parameter is deprecated as it has no effect with dnf as an underlying package manager. " \
      "This feature will be removed from module 'yum_repository' in ansible-core version 2.22.",
    ])

    failed = PluginSpecHelper.run("yum_repository", {
      "name"        => "depstructfail",
      "description" => "d",
      "baseurl"     => "https://example.com",
      "keepalive"   => "true",
      "owner"       => "nosuchuser_fb3207",
      "reposdir"    => yum3207_repo_dir,
    })
    failed["failed"].as_bool.must_equal(true)
    failed["deprecations"].as_a.map { |entry| entry["msg"].as_s }.must_equal([
      "'keepalive' parameter is deprecated as it has no effect with dnf as an underlying package manager.",
    ])
  end

  it "warns for every option whose alias is also set, in argument_spec order" do
    result = PluginSpecHelper.run("yum_repository", {
      "name"           => "aliaswarn",
      "description"    => "d",
      "baseurl"        => "https://example.com",
      "exclude"        => "a",
      "excludepkgs"    => "b",
      "sslcacert"      => "/canon/ca",
      "ca_cert"        => "/alias/ca",
      "sslclientcert"  => "/canon/cert",
      "client_cert"    => "/alias/cert",
      "sslclientkey"   => "/canon/key",
      "client_key"     => "/alias/key",
      "sslverify"      => "true",
      "validate_certs" => "false",
      "attributes"     => "+i",
      "attr"           => "+i",
      "reposdir"       => yum3207_repo_dir,
    })

    result["warnings"].as_a.map(&.as_s).must_equal([
      "Both option exclude and its alias excludepkgs are set.",
      "Both option sslcacert and its alias ca_cert are set.",
      "Both option sslclientcert and its alias client_cert are set.",
      "Both option sslclientkey and its alias client_key are set.",
      "Both option sslverify and its alias validate_certs are set.",
      "Both option attributes and its alias attr are set.",
    ])
  end

  it "censors no_log password values by remove_values' raw-value rules" do
    result = PluginSpecHelper.run("yum_repository", {
      "name"           => "nolog",
      "description"    => "d",
      "baseurl"        => "https://example.com",
      "password"       => "mysecretpw",
      "proxy_password" => "myproxypw",
      "reposdir"       => yum3207_repo_dir,
    })
    after = result["diff"].as_h["after"].as_s
    after.must_include("password = ********\n")
    after.must_include("proxy_password = ********\n")
    result.to_json.wont_include("mysecretpw")
    result.to_json.wont_include("myproxypw")

    bool_pw = PluginSpecHelper.run_raw("yum_repository", {
      "name"        => JSON::Any.new("boolpw"),
      "description" => JSON::Any.new("d"),
      "baseurl"     => JSON::Any.new("https://example.com"),
      "password"    => JSON::Any.new(Krikri::NON_STRING_PARAM_PREFIX + "true"),
      "reposdir"    => JSON::Any.new(yum3207_repo_dir),
    })
    bool_pw["diff"].as_h["after"].as_s.must_include("password = True\n")

    int_pw = PluginSpecHelper.run_raw("yum_repository", {
      "name"        => JSON::Any.new("intpw"),
      "description" => JSON::Any.new("d"),
      "baseurl"     => JSON::Any.new("https://example.com"),
      "password"    => JSON::Any.new(Krikri::NON_STRING_PARAM_PREFIX + "12345"),
      "reposdir"    => JSON::Any.new(yum3207_repo_dir),
    })
    int_pw["diff"].as_h["after"].as_s.must_include("password = ********\n")

    list_pw = PluginSpecHelper.run_raw("yum_repository", {
      "name"        => JSON::Any.new("listpw"),
      "description" => JSON::Any.new("d"),
      "baseurl"     => JSON::Any.new("https://example.com"),
      "password"    => JSON::Any.new(Krikri::NON_STRING_PARAM_PREFIX + ["alpha", "beta"].to_json),
      "reposdir"    => JSON::Any.new(yum3207_repo_dir),
    })
    list_pw["diff"].as_h["after"].as_s.must_include("password = ['********', '********']\n")
    File.read(yum3207_repo_path("listpw")).must_include("password = ['alpha', 'beta']\n")

    dict_pw = PluginSpecHelper.run_raw("yum_repository", {
      "name"           => JSON::Any.new("dictpw"),
      "description"    => JSON::Any.new("d"),
      "baseurl"        => JSON::Any.new("https://example.com"),
      "proxy_password" => JSON::Any.new(Krikri::NON_STRING_PARAM_PREFIX + {"k" => "gamma"}.to_json),
      "reposdir"       => JSON::Any.new(yum3207_repo_dir),
    })
    dict_pw["diff"].as_h["after"].as_s.must_include("proxy_password = {'k': '********'}\n")

    dep_pw = PluginSpecHelper.run("yum_repository", {
      "name"         => "deppw",
      "description"  => "d",
      "baseurl"      => "https://example.com",
      "password"     => "parameter",
      "http_caching" => "packages",
      "reposdir"     => yum3207_repo_dir,
    })
    dep_pw["diff"].as_h["after"].as_s.must_include("password = ********\n")
    dep_pw["deprecations"].as_a[0]["msg"].as_s.must_equal(
      "'http_caching' parameter is deprecated as it has no effect with dnf as an underlying package manager.")
    dep_pw["_ansible_core_deprecations"].as_a[0].as_s.must_include("'http_caching' parameter is deprecated")

    warn_pw = PluginSpecHelper.run("yum_repository", {
      "name"        => "warnpw",
      "description" => "d",
      "baseurl"     => "https://example.com",
      "password"    => "option",
      "exclude"     => "a",
      "excludepkgs" => "b",
      "reposdir"    => yum3207_repo_dir,
    })
    warn_pw["warnings"].as_a[0].as_s.must_equal(
      "Both option exclude and its alias excludepkgs are set.")
  end

  it "masks the fail_json msg/details but keeps the exception detail unmasked" do
    dir = yum3207_repo_dir
    dest = File.join(dir, "sub/o'brien.repo")
    result = PluginSpecHelper.run("yum_repository", {
      "name"        => "q",
      "description" => "d",
      "baseurl"     => "https://example.com",
      "file"        => "sub/o'brien",
      "password"    => "o'brien",
      "reposdir"    => dir,
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Problems handling file \"#{dest.sub("o'brien", "********")}\".")
    result["details"].as_s.must_equal(
      "[Errno 2] No such file or directory: \"#{dest.sub("o'brien", "********")}\"")
    result["_ansible_error_detail"].as_s.must_equal(
      "Problems handling file \"#{dest}\": [Errno 2] No such file or directory: \"#{dest}\"")
  end

  it "uses Python repr quoting for paths in save errors" do
    dir = File.join(yum3207_repo_dir, "q'dir")
    Dir.mkdir_p(dir)
    dest = File.join(dir, "sub/o'brien.repo")
    result = PluginSpecHelper.run("yum_repository", {
      "name"        => "q",
      "description" => "d",
      "baseurl"     => "https://example.com",
      "file"        => "sub/o'brien",
      "reposdir"    => dir,
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Problems handling file \"#{dest}\".")
    result["details"].as_s.must_equal("[Errno 2] No such file or directory: \"#{dest}\"")
  end

  it "normalizes CR/CRLF into continuation lines on disk while the diff keeps raw values" do
    dir = yum3207_repo_dir
    result = PluginSpecHelper.run("yum_repository", {
      "name"        => "crwrite",
      "description" => "first\r\nsecond\rthird",
      "baseurl"     => "https://example.com",
      "priority"    => "1\r2",
      "reposdir"    => dir,
    })
    result["diff"].as_h["after"].as_s.must_equal(
      "[crwrite]\nbaseurl = https://example.com\nname = first\r\nsecond\rthird\npriority = 1\r2\n\n")
    File.read(yum3207_repo_path("crwrite")).must_equal(
      "[crwrite]\nbaseurl = https://example.com\nname = first\n\tsecond\n\tthird\npriority = 1\n\t2\n\n")
  end

  it "escapes non-printable characters in configparser error messages like Python repr" do
    File.write(yum3207_repo_path("bom"), "\uFEFF[bom]\nname = B\n")
    result = PluginSpecHelper.run("yum_repository", {
      "name"        => "bom",
      "description" => "d",
      "baseurl"     => "https://example.com",
      "reposdir"    => yum3207_repo_dir,
    })
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal(
      "Task failed: Module failed: File contains no section headers.\n" \
      "file: '#{yum3207_repo_path("bom")}', line: 1\n'\\ufeff[bom]\\n'")
  end

  it "crashes like basic.py when chmod is refused, but swallows symlink EPERM" do
    status, failure = Yum3207ChmodHarness.new.apply_mode_for_test("/proc/version", "0644", false)
    status.must_equal(false)
    if failed = failure
      failed.msg.must_match(/\ATask failed: Module failed: \[Errno \d+\] [^:]+: b'\/proc\/version'\z/)
    else
      flunk("expected a chmod crash result")
    end

    link = PluginSpecHelper.tmp_path("proc-version-link")
    File.symlink("/proc/version", link)
    status, failure = Yum3207ChmodHarness.new.apply_mode_for_test(link, "0644", false)
    status.must_equal(false)
    failure.must_be_nil
  end
end
