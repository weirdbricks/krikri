require "../minitest_helper"
require "../../src/krikri/base_plugin"
require "../../src/krikri/plugin_helpers/run_command_failure"

# The ONE place a spawn that never started becomes a module result (issue
# #2509 consolidated command/shell/apt/dnf5/git/pip/make/svn/composer onto
# it). These specs pin the pieces every one of those call sites relies on:
# the errno an exception maps to, the Python OSError text the [ERROR] block
# composes, the two internal detail keys the modules ship, and a PATH search
# that never consults the working directory.
describe Krikri::PluginHelpers::RunCommandFailure do
  it "names an errno the way Python's OSError str() does" do
    Krikri::PluginHelpers::RunCommandFailure.reason_for(2).must_equal("No such file or directory")
    Krikri::PluginHelpers::RunCommandFailure.reason_for(13).must_equal("Permission denied")
    Krikri::PluginHelpers::RunCommandFailure.reason_for(8).must_equal("Exec format error")
    Krikri::PluginHelpers::RunCommandFailure.exception_text("php", 2)
      .must_equal("[Errno 2] No such file or directory: b'php'")
  end

  it "maps the File::Error Crystal raises out of a spawn, and keeps any other exception's own message" do
    missing = File::Error.from_os_error("boom", Errno::ENOENT, file: "x")
    denied = File::Error.from_os_error("boom", Errno::EACCES, file: "x")
    Krikri::PluginHelpers::RunCommandFailure.errno_for(missing).must_equal(2)
    Krikri::PluginHelpers::RunCommandFailure.errno_for(denied).must_equal(13)
    Krikri::PluginHelpers::RunCommandFailure.errno_for(Exception.new("boom"))
      .must_equal(Krikri::PluginHelpers::RunCommandFailure::GENERIC_FAILURE_ERRNO)
    Krikri::PluginHelpers::RunCommandFailure.text_for(denied, "/opt/php")
      .must_equal("[Errno 13] Permission denied: b'/opt/php'")
    Krikri::PluginHelpers::RunCommandFailure.text_for(Exception.new("boom"), "/opt/php").must_equal("boom")
  end

  it "builds real's fail_json(exception=...) shape for a spawn that never started" do
    result = Krikri::PluginHelpers::RunCommandFailure.exec_failure("/does/not/exist", 2, "/does/not/exist --version")
    result.failed?.must_equal(true)
    result.changed?.must_equal(false)
    result.msg.must_equal("Error executing command.")
    result.extra["rc"].as_i.must_equal(2)
    result.extra["cmd"].as_s.must_equal("/does/not/exist --version")
    result.extra["stdout"].as_s.must_equal("")
    result.extra["exception"].as_s.must_equal("[Errno 2] No such file or directory: b'/does/not/exist'")
  end

  it "hands the pre-composed text through _ansible_error_detail for the modules that ship it" do
    result = Krikri::PluginHelpers::RunCommandFailure.exec_failure_detail("dnf", 2, "dnf install -y python3-dnf",
      key_order: ["rc", "failed", "msg"])
    result.extra["_ansible_error_detail"].as_s
      .must_equal("Error executing command: [Errno 2] No such file or directory: b'dnf'")
    result.extra.has_key?("exception").must_equal(false)
    result.key_order.must_equal(["rc", "failed", "msg"])
  end

  it "searches PATH without ever stat'ing the working directory" do
    blocked = PluginSpecHelper.tmp_path("blocked-path-2509")
    Dir.mkdir_p(blocked)
    File.chmod(blocked, 0o000)
    begin
      # An unstatable PATH component is not the command's own failure: the
      # search skips it and the later component still resolves.
      Krikri::PluginHelpers::RunCommandFailure.search_path("sh", "#{blocked}:/bin").must_equal("/bin/sh")
      Krikri::PluginHelpers::RunCommandFailure.search_path("krikri-2509-no-such-binary", "#{blocked}:/bin").must_be_nil
      Krikri::PluginHelpers::RunCommandFailure.exec_check("krikri-2509-no-such-binary", "#{blocked}:/bin")
        .must_equal({2, "No such file or directory"})
    ensure
      File.chmod(blocked, 0o700)
    end
  end

  # basic.py's _clean_args, the `cmd` a never-started exec reports (issue
  # #2615): the EXPANDED argv is what run_command censors and quotes, and a
  # password-ish token's value never reaches the result.
  it "renders a spawn failure's cmd the way _clean_args does" do
    helper = Krikri::PluginHelpers::RunCommandFailure
    helper.clean_args(["/nope", "--password=sekrit", "--user", "bob"])
      .must_equal("/nope '--password=********' --user bob")
    # A password-ish flag without '=' censors the NEXT token instead.
    helper.clean_args(["mysql", "--password", "sekrit"]).must_equal("mysql --password '********'")
    # heuristic_log_sanitize blanks a URL's credentials before quoting.
    helper.clean_args(["git", "clone", "https://user:sekrit@example.com/repo.git"])
      .must_equal("git clone 'https://user:********@example.com/repo.git'")
    # An empty token and one with shell metacharacters are quoted like shlex.quote.
    helper.clean_args(["", "a b"]).must_equal("'' 'a b'")
  end

  it "reports run_command's generic-exception branch for a non-OSError failure" do
    result = Krikri::PluginHelpers::RunCommandFailure.generic_failure("list index out of range", "")
    result.failed?.must_equal(true)
    result.changed?.must_equal(false)
    result.msg.must_equal("Error executing command.")
    result.extra["rc"].as_i.must_equal(257)
    result.extra["cmd"].as_s.must_equal("")
    result.extra["exception"].as_s.must_equal("list index out of range")
  end
end
