require "../minitest_helper"
require "file_utils"

# Issue #2675: real community.docker's CLI-client prefix (_cli_base in
# module_utils/_common_cli.py) and its version probe (call_cli_json
# over `docker version --format '{{ json . }}'`).
#
# Shim-recorded against ansible-playbook 2.21.6 + community.docker
# 5.2.1, every call carries the same prefix in this exact order:
#   <cli> [--host <docker_host>] [--tlsverify|--tls]
#         [--tlscacert <ca_path>] [--tlscert <client_cert>]
#         [--tlskey <client_key>] [--context <cli_context>] <args...>
# (--host is the default unix socket when neither docker_host: nor
# cli_context: is given, and is omitted entirely under a context.)
#
# The version probe parses JSON: a CLI answering rc=0 with no output
# (/bin/true) fails with call_cli_json's "Error while parsing JSON
# output of ..." shape, cmd/rc/stdout/stderr included - krikri used to
# accept it.
#
# And the compose modules resolve their version through
# `docker compose version` first, falling back to the `docker info`
# plugin scan (get_client_plugin_info) when that fails: no compose
# plugin anywhere fails with "Docker CLI <cli> does not have the
# compose plugin installed".
#
# The stub below records every argv line and answers by subcommand, so
# these specs need no daemon.

# Writes a recording stub docker CLI into *dir*. *compose_version_rc*
# / *compose_version_stdout* shape the `compose version` answer;
# *info_stdout* / *info_rc* shape `docker info`. Every other compose
# call exits 0 silently (a pull with no events).
private def probe_stub(dir : String, compose_version_stdout : String = %({"version": "2.24.0"}),
                       compose_version_rc : Int32 = 0,
                       info_stdout : String = %({"ClientInfo": {"Plugins": [{"Name": "compose", "Version": "v2.24.0"}]}}),
                       info_rc : Int32 = 0,
                       version_stdout : String = %({"Server": {"ApiVersion": "1.43"}})) : String
  log = File.join(dir, "argv.log")
  script = File.join(dir, "fake-docker")
  File.write(script, <<-SH)
    #!/bin/sh
    echo "$*" >> '#{log}'
    # Find the subcommand past the global flags (_cli_base prefix).
    while [ $# -gt 0 ]; do
      case "$1" in
        --host|--tlscacert|--tlscert|--tlskey|--context) shift 2 ;;
        --tlsverify|--tls) shift ;;
        *) break ;;
      esac
    done
    case "$1" in
      version) printf '%s\\n' '#{version_stdout.gsub("'", "'\\''")}' ;;
      info) printf '%s\\n' '#{info_stdout.gsub("'", "'\\''")}'; exit #{info_rc} ;;
      compose)
        shift
        case "$1" in
          version) printf '%s\\n' '#{compose_version_stdout.gsub("'", "'\\''")}'; exit #{compose_version_rc} ;;
        esac
        ;;
    esac
    exit 0
    SH
  File.chmod(script, 0o755)
  script
end

private def probe_argv_log(dir : String) : Array(String)
  path = File.join(dir, "argv.log")
  File.exists?(path) ? File.read_lines(path) : [] of String
end

private def probe_project(dir : String) : String
  proj = File.join(dir, "proj")
  FileUtils.mkdir_p(proj)
  File.write(File.join(proj, "compose.yaml"), "services: {}\n")
  proj
end

describe "docker CLI _cli_base prefix (#2675)" do
  it "prepends host, tlsverify and cert flags to every call, in order" do
    dir = PluginSpecHelper.tmp_path("cli-base-tlsverify")
    FileUtils.mkdir_p(dir)
    stub = probe_stub(dir)
    # Every call (version probe, compose version, pull) goes through
    # the same prefix - the recorded log is the assertion.
    result = PluginSpecHelper.run("docker_compose_v2_pull", {
      "project_src"    => probe_project(dir),
      "docker_cli"     => stub,
      "docker_host"    => "tcp://example.invalid:2376",
      "validate_certs" => "true",
      "ca_path"        => "/tmp/krikri-ca.pem",
      "client_cert"    => "/tmp/krikri-cert.pem",
      "client_key"     => "/tmp/krikri-key.pem",
    })
    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true, result.to_json)
    prefix = "--host tcp://example.invalid:2376 --tlsverify --tlscacert /tmp/krikri-ca.pem --tlscert /tmp/krikri-cert.pem --tlskey /tmp/krikri-key.pem"
    lines = probe_argv_log(dir)
    assert(lines.size >= 3, "expected at least 3 recorded calls, got #{lines.size}: #{lines.inspect}")
    lines.each { |line| assert(line.starts_with?(prefix), "expected #{line.inspect} to start with #{prefix.inspect}") }
    lines.first.must_include("version --format {{ json . }}")
  end

  it "uses --tls (not --tlsverify) for tls: alone and still passes cert paths" do
    dir = PluginSpecHelper.tmp_path("cli-base-tls")
    FileUtils.mkdir_p(dir)
    stub = probe_stub(dir)
    result = PluginSpecHelper.run("docker_compose_v2_pull", {
      "project_src" => probe_project(dir),
      "docker_cli"  => stub,
      "docker_host" => "tcp://example.invalid:2376",
      "tls"         => "true",
      "ca_path"     => "/tmp/krikri-ca.pem",
      "client_cert" => "/tmp/krikri-cert.pem",
      "client_key"  => "/tmp/krikri-key.pem",
    })
    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true, result.to_json)
    assert(probe_argv_log(dir).first.starts_with?("--host tcp://example.invalid:2376 --tls --tlscacert /tmp/krikri-ca.pem --tlscert /tmp/krikri-cert.pem --tlskey /tmp/krikri-key.pem"), probe_argv_log(dir).first)
  end

  it "reads the cert aliases (cacert_path/cert_path/key_path) in the same positions" do
    dir = PluginSpecHelper.tmp_path("cli-base-aliases")
    FileUtils.mkdir_p(dir)
    stub = probe_stub(dir)
    result = PluginSpecHelper.run("docker_compose_v2_pull", {
      "project_src" => probe_project(dir),
      "docker_cli"  => stub,
      "docker_host" => "tcp://example.invalid:2376",
      "tls_verify"  => "true",
      "cacert_path" => "/tmp/krikri-ca2.pem",
      "cert_path"   => "/tmp/krikri-cert2.pem",
      "key_path"    => "/tmp/krikri-key2.pem",
    })
    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true, result.to_json)
    assert(probe_argv_log(dir).first.starts_with?("--host tcp://example.invalid:2376 --tlsverify --tlscacert /tmp/krikri-ca2.pem --tlscert /tmp/krikri-cert2.pem --tlskey /tmp/krikri-key2.pem"), probe_argv_log(dir).first)
  end

  it "omits --host under a cli_context and appends --context last" do
    dir = PluginSpecHelper.tmp_path("cli-base-context")
    FileUtils.mkdir_p(dir)
    stub = probe_stub(dir)
    result = PluginSpecHelper.run("docker_compose_v2_pull", {
      "project_src" => probe_project(dir),
      "docker_cli"  => stub,
      "cli_context" => "krikri-ctx",
      "tls"         => "true",
      "client_cert" => "/tmp/krikri-cert.pem",
      "client_key"  => "/tmp/krikri-key.pem",
    })
    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true, result.to_json)
    first = probe_argv_log(dir).first
    first.wont_include("--host")
    assert(first.starts_with?("--tls --tlscert /tmp/krikri-cert.pem --tlskey /tmp/krikri-key.pem --context krikri-ctx version"), first)
  end

  it "passes the default host explicitly when nothing is given" do
    dir = PluginSpecHelper.tmp_path("cli-base-default")
    FileUtils.mkdir_p(dir)
    stub = probe_stub(dir)
    result = PluginSpecHelper.run("docker_compose_v2_pull", {
      "project_src" => probe_project(dir),
      "docker_cli"  => stub,
    })
    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true, result.to_json)
    assert(probe_argv_log(dir).first.starts_with?("--host unix:///var/run/docker.sock version"), probe_argv_log(dir).first)
  end
end

describe "docker CLI version probe JSON parsing (#2675)" do
  it "fails /bin/true with real's parse shape, cmd/rc/stdout/stderr included" do
    # Real (2.21.6 + 5.2.1), docker_cli: /bin/true:
    #   msg = "Error while parsing JSON output of /bin/true --host
    #          unix:///var/run/docker.sock version --format '{{ json . }}':
    #          Expecting value: line 1 column 1 (char 0)\nJSON output: \n\nError output:\n"
    #   rc = 0, stdout = "", stderr = ""
    dir = PluginSpecHelper.tmp_path("cli-probe-true")
    FileUtils.mkdir_p(dir)
    result = PluginSpecHelper.run("docker_compose_v2_pull", {
      "project_src" => probe_project(dir),
      "docker_cli"  => "/bin/true",
    })
    result["failed"].as_bool.must_equal(true)
    cmd = "/bin/true --host unix:///var/run/docker.sock version --format '{{ json . }}'"
    result["cmd"].as_s.must_equal(cmd)
    result["msg"].as_s.must_equal("Error while parsing JSON output of #{cmd}: Expecting value: line 1 column 1 (char 0)\nJSON output: \n\nError output:\n")
    result["rc"].as_i.must_equal(0)
    result["stdout"].as_s.must_equal("")
    result["stderr"].as_s.must_equal("")
  end

  it "fails garbage version output with the same shape" do
    dir = PluginSpecHelper.tmp_path("cli-probe-garbage")
    FileUtils.mkdir_p(dir)
    stub = probe_stub(dir, version_stdout: "not json at all")
    result = PluginSpecHelper.run("docker_compose_v2_pull", {
      "project_src" => probe_project(dir),
      "docker_cli"  => stub,
      "docker_host" => "tcp://example.invalid:2376",
    })
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("Error while parsing JSON output of #{stub} --host tcp://example.invalid:2376 version --format '{{ json . }}': Expecting value: line 1 column 1 (char 0)\nJSON output: not json at all\n\n\nError output:\n")
    result["rc"].as_i.must_equal(0)
    result["stdout"].as_s.must_equal("not json at all\n")
  end

  it "still fails a non-zero version rc with the run_command shape" do
    dir = PluginSpecHelper.tmp_path("cli-probe-rc")
    FileUtils.mkdir_p(dir)
    script = File.join(dir, "fake-docker")
    File.write(script, "#!/bin/sh\necho 'daemon down' >&2\nexit 3\n")
    File.chmod(script, 0o755)
    result = PluginSpecHelper.run("docker_compose_v2_pull", {
      "project_src" => probe_project(dir),
      "docker_cli"  => script,
    })
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("daemon down")
    result["rc"].as_i.must_equal(3)
    result["cmd"].as_s.must_equal("#{script} --host unix:///var/run/docker.sock version --format '{{ json . }}'")
  end
end

describe "docker compose plugin info fallback (#2675)" do
  it "fails with the missing-plugin wording when compose version fails and info lists no compose" do
    dir = PluginSpecHelper.tmp_path("cli-compose-missing")
    FileUtils.mkdir_p(dir)
    stub = probe_stub(dir,
      compose_version_stdout: "", compose_version_rc: 1,
      info_stdout: %({"ClientInfo": {"Plugins": [{"Name": "buildx", "Version": "v0.17.0"}]}}))
    result = PluginSpecHelper.run("docker_compose_v2_pull", {
      "project_src" => probe_project(dir),
      "docker_cli"  => stub,
    })
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Docker CLI #{stub} does not have the compose plugin installed")
    result["changed"].as_bool.must_equal(false)
    # The fallback really consulted docker info.
    probe_argv_log(dir).join("\n").must_include("info --format {{ json . }}")
  end

  it "falls back to a dev compose version from the CLI probe too" do
    dir = PluginSpecHelper.tmp_path("cli-compose-dev-cli")
    FileUtils.mkdir_p(dir)
    stub = probe_stub(dir,
      compose_version_stdout: %({"version": "dev"}),
      info_stdout: %({"ClientInfo": {"Plugins": []}}))
    result = PluginSpecHelper.run("docker_compose_v2_pull", {
      "project_src" => probe_project(dir),
      "docker_cli"  => stub,
    })
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Docker CLI #{stub} does not have the compose plugin installed")
  end

  it "fails with real's dev wording when the info plugin reports dev" do
    dir = PluginSpecHelper.tmp_path("cli-compose-dev-info")
    FileUtils.mkdir_p(dir)
    stub = probe_stub(dir,
      compose_version_stdout: "", compose_version_rc: 1,
      info_stdout: %({"ClientInfo": {"Plugins": [{"Name": "compose", "Version": "dev"}]}}))
    result = PluginSpecHelper.run("docker_compose_v2_pull", {
      "project_src" => probe_project(dir),
      "docker_cli"  => stub,
    })
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal(%(Docker CLI #{stub} has a compose plugin installed, but it reports version "dev". Please use a version of the plugin that returns a proper version.))
  end

  it "uses the info plugin version when compose version fails" do
    dir = PluginSpecHelper.tmp_path("cli-compose-fallback-ok")
    FileUtils.mkdir_p(dir)
    stub = probe_stub(dir,
      compose_version_stdout: "", compose_version_rc: 1,
      info_stdout: %({"ClientInfo": {"Plugins": [{"Name": "compose", "Version": "v2.24.5"}]}}))
    result = PluginSpecHelper.run("docker_compose_v2_pull", {
      "project_src" => probe_project(dir),
      "docker_cli"  => stub,
    })
    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true, result.to_json)
    probe_argv_log(dir).last.must_include(" compose --ansi never")
  end

  it "surfaces an info failure in the run_command shape" do
    dir = PluginSpecHelper.tmp_path("cli-compose-info-rc")
    FileUtils.mkdir_p(dir)
    stub = probe_stub(dir,
      compose_version_stdout: "", compose_version_rc: 1, info_rc: 2)
    result = PluginSpecHelper.run("docker_compose_v2_pull", {
      "project_src" => probe_project(dir),
      "docker_cli"  => stub,
      "docker_host" => "tcp://example.invalid:2376",
    })
    result["failed"].as_bool.must_equal(true)
    result["rc"].as_i.must_equal(2)
    result["cmd"].as_s.must_equal("#{stub} --host tcp://example.invalid:2376 info --format '{{ json . }}'")
  end
end
