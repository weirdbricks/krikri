require "../minitest_helper"
require "file_utils"
require "../../src/krikri/plugin_helpers/python_lib_gate"

# community.general's module_utils import gate (fail_imports in
# plugins/module_utils/redis.py) must fire BEFORE any connection attempt
# on a target whose Python cannot import the `redis` library, and only
# then: where the library imports, the task runs. The corpus case
# (3120-redis-missing-lib) pins the full transcript of the failure arm
# against real ansible-core 2.21.6 + community.general 12.5.0; these
# specs pin the parts of the same gate a transcript cannot run
# in-process - the ordering against argument validation and the command
# dispatch, the certifi half fail_imports gates behind `tls: true`, and
# the pass-through where the libraries import (issue #3120).
#
# Both branches are forced deterministically with stub packages on
# PYTHONPATH (the same pattern aws_boto3_gate_test and
# deb822_repository_test use): a PYTHONPATH entry precedes site-packages
# in sys.path, so a stub `redis` package whose __init__ raises
# ModuleNotFoundError makes `from redis import Redis` fail under whatever
# interpreter the gate spawns, on every host - and a stub that defines
# `Redis` makes it import everywhere, including a host with no
# python3-redis installed. The env reaches the probe because the plugin
# spawns python with an inherited environment (Process.run without an
# env: argument), so PYTHONPATH flows test process -> plugin -> python.

# The gate's failure message names the interpreter's sys.executable; the
# specs compare against the same helper the plugin builds it with.
private def redis_gate_lib_message(library : String) : String
  python = Krikri.target_python_executable
  raise "no python on this host (the gate needs an interpreter to report)" unless python
  Krikri.missing_required_lib_message(library, python)
end

# The stub tree every spec runs against: `redis` raises (imports nowhere)
# unless a spec asks for the importable stub, and `certifi` always raises
# so the tls: true arm can be exercised with redis present.
private def redis_gate_stub_root(name : String, redis : String) : String
  root = PluginSpecHelper.tmp_path(name)
  FileUtils.rm_rf(root)
  FileUtils.mkdir_p(File.join(root, "redis"))
  File.write(File.join(root, "redis", "__init__.py"), redis)
  FileUtils.mkdir_p(File.join(root, "certifi"))
  File.write(File.join(root, "certifi", "__init__.py"),
    "raise ModuleNotFoundError(\"No module named 'certifi'\")\n")
  root
end

private def redis_gate_missing_stub : String
  "raise ModuleNotFoundError(\"No module named 'redis'\")\n"
end

private def redis_gate_importable_stub : String
  "class Redis:\n    pass\n\n\nclass StrictRedis(Redis):\n    pass\n\n\n__version__ = '5.0.0'\n"
end

describe "redis module_utils import gate at plugin level" do
  it "fails the task with missing_required_lib and the captured import traceback" do
    result = PluginSpecHelper.run("redis", {
      "command" => "config",
      "name"    => "maxclients",
      "value"   => "1000",
    }, env: {"PYTHONPATH" => redis_gate_stub_root("redis-gate-missing", redis_gate_missing_stub)})

    result["failed"].as_bool.must_equal(true)
    result["changed"].as_bool.must_equal(false)
    result["msg"].as_s.must_equal(redis_gate_lib_message("redis"))
    # real hands fail_json its `traceback` key from module_utils' own
    # traceback.format_exc(): one frame - the module_utils file inside the
    # ansiballz payload zip - plus Python's own error line. Everything but
    # the payload directory (a per-run random draw real itself disagrees
    # on between two runs) is fixed text.
    result["traceback"].as_s.matches?(
      %r{\ATraceback \(most recent call last\):\n  File "[^"]*/ansible_community\.general\.redis_payload_[a-z0-9_]{8}/ansible_community\.general\.redis_payload\.zip/ansible_collections/community/general/plugins/module_utils/redis\.py", line 18, in <module>\n    from redis import Redis\nModuleNotFoundError: No module named 'redis'\n\z}
    ).must_equal(true)
  end

  it "runs the command where the target's python can import redis" do
    # The gate is an import probe, not a host assumption: with the library
    # importable the task carries on to the connection attempt, and a
    # refused port is the module's own connection failure - exactly what
    # real reports with redis installed and no server listening.
    probe = TCPServer.new("127.0.0.1", 0)
    port = probe.local_address.port
    probe.close

    result = PluginSpecHelper.run("redis", {
      "command"    => "config",
      "name"       => "bind",
      "value"      => "0.0.0.0",
      "login_host" => "127.0.0.1",
      "login_port" => port.to_s,
    }, env: {"PYTHONPATH" => redis_gate_stub_root("redis-gate-present", redis_gate_importable_stub)})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal(
      "unable to connect to database: Error 111 connecting to 127.0.0.1:#{port}. Connection refused."
    )
  end

  it "validates arguments before the gate, like AnsibleModule() precedes fail_imports" do
    # real's main() builds AnsibleModule first, so a bad `command` choice
    # is an argument-validation failure even on a target that cannot
    # import the library at all (live-verified vs 2.21.6).
    result = PluginSpecHelper.run("redis", {
      "command" => "bogus",
    }, env: {"PYTHONPATH" => redis_gate_stub_root("redis-gate-argspec", redis_gate_missing_stub)})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("value of command must be one of: config, flush, replica, slave, got: bogus")
  end

  it "gates before the command dispatch, so a task with no command still reports the library" do
    # fail_imports runs before the "A valid command must be provided"
    # branch (live-verified vs 2.21.6).
    result = PluginSpecHelper.run("redis", {
      "name"  => "bind",
      "value" => "0.0.0.0",
    }, env: {"PYTHONPATH" => redis_gate_stub_root("redis-gate-no-command", redis_gate_missing_stub)})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal(redis_gate_lib_message("redis"))
  end

  it "gates on certifi only when the task sets tls" do
    # fail_imports(module, module.params["tls"]) - the certifi half is
    # conditional on tls, so a plain run never needs it (live-verified vs
    # 2.21.6 in a bare venv with neither package).
    probe = TCPServer.new("127.0.0.1", 0)
    port = probe.local_address.port
    probe.close

    result = PluginSpecHelper.run("redis", {
      "command"    => "config",
      "name"       => "bind",
      "value"      => "0.0.0.0",
      "login_host" => "127.0.0.1",
      "login_port" => port.to_s,
    }, env: {"PYTHONPATH" => redis_gate_stub_root("redis-gate-certifi-plain", redis_gate_importable_stub)})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal(
      "unable to connect to database: Error 111 connecting to 127.0.0.1:#{port}. Connection refused."
    )
  end

  it "fails a tls task with missing_required_lib('certifi') and its own traceback frame" do
    result = PluginSpecHelper.run("redis", {
      "command" => "config",
      "name"    => "bind",
      "value"   => "0.0.0.0",
      "tls"     => "true",
    }, env: {"PYTHONPATH" => redis_gate_stub_root("redis-gate-certifi", redis_gate_importable_stub)})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal(redis_gate_lib_message("certifi"))
    result["traceback"].as_s.matches?(
      %r{\ATraceback \(most recent call last\):\n  File "[^"]*/ansible_community\.general\.redis_payload_[a-z0-9_]{8}/ansible_community\.general\.redis_payload\.zip/ansible_collections/community/general/plugins/module_utils/redis\.py", line 29, in <module>\n    import certifi\nModuleNotFoundError: No module named 'certifi'\n\z}
    ).must_equal(true)
  end

  it "joins both messages and both tracebacks when tls needs certifi and both are missing" do
    # real joins the errors with "\n" (redis's first) and the captured
    # tracebacks with "\n" - each traceback already ends in a newline, so
    # the two blocks sit on adjacent blank lines (live-verified vs 2.21.6
    # in a bare venv with neither package). Both frames come from the same
    # payload, so the capture group must repeat verbatim.
    result = PluginSpecHelper.run("redis", {
      "command" => "config",
      "name"    => "bind",
      "value"   => "0.0.0.0",
      "tls"     => "true",
    }, env: {"PYTHONPATH" => redis_gate_stub_root("redis-gate-both", redis_gate_missing_stub)})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal(redis_gate_lib_message("redis") + "\n" + redis_gate_lib_message("certifi"))
    result["traceback"].as_s.matches?(
      %r{\ATraceback \(most recent call last\):\n  File "([^"]*/ansible_community\.general\.redis_payload_[a-z0-9_]{8})/ansible_community\.general\.redis_payload\.zip/ansible_collections/community/general/plugins/module_utils/redis\.py", line 18, in <module>\n    from redis import Redis\nModuleNotFoundError: No module named 'redis'\n\nTraceback \(most recent call last\):\n  File "\1/ansible_community\.general\.redis_payload\.zip/ansible_collections/community/general/plugins/module_utils/redis\.py", line 29, in <module>\n    import certifi\nModuleNotFoundError: No module named 'certifi'\n\z}
    ).must_equal(true)
  end
end
