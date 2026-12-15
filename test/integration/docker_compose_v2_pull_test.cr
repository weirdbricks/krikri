require "../minitest_helper"
require "file_utils"

# community.docker.docker_compose_v2_pull - previously an unimplemented
# collection module (issue #2502: frack113.ludus_ghosts_server's "Pull
# images" task was dropped as an unimplemented plugin, so the play ran on
# to the next task's fatal where real failed this one - flipping the
# recap and the exit code). These specs drive the plugin binary directly
# through the same stdin-JSON entrypoint PluginManager uses.
#
# Everything past the argument-spec checks needs a docker CLI. A stub
# script stands in for it: what is under test is the module's own
# behaviour (the compose argv, the stderr event parsing, the result keys),
# not a daemon, a registry or a network, so the stub answers the two
# version probes and then replays a fixed pull outcome - the same device
# the issue's divergence corpus case uses.

# Writes a stub `docker` CLI into *dir* whose `compose pull` replays
# *stderr*/*stdout* and exits *rc*, and whose `compose version` reports
# *compose_version*. Every invocation's argv is appended to argv.log, so a
# spec can assert the exact compose command line without a daemon.
private def compose_pull_stub(dir : String, stderr : String, rc : Int32,
                              stdout : String = "", compose_version : String = "2.18.0") : String
  log = File.join(dir, "argv.log")
  err_path = File.join(dir, "pull-stderr.txt")
  out_path = File.join(dir, "pull-stdout.txt")
  File.write(err_path, stderr)
  File.write(out_path, stdout)
  script = File.join(dir, "fake-docker")
  File.write(script, <<-SH)
    #!/bin/sh
    echo "$*" >> '#{log}'
    if [ "$1" = "--host" ]; then shift 2; fi
    case "$1" in
      version) echo '{"Client":{"Version":"24.0.7"},"Server":{"Version":"24.0.7"}}' ;;
      compose)
        shift
        case "$1" in
          version) echo '{"version":"#{compose_version}"}' ;;
          *)
            cat '#{out_path}'
            cat '#{err_path}' >&2
            exit #{rc}
            ;;
        esac
        ;;
    esac
    exit 0
    SH
  File.chmod(script, 0o755)
  script
end

private def compose_pull_argv_log(dir : String) : Array(String)
  path = File.join(dir, "argv.log")
  File.exists?(path) ? File.read_lines(path) : [] of String
end

# A project directory the module's own checks accept.
private def compose_pull_project(dir : String) : String
  proj = File.join(dir, "proj")
  FileUtils.mkdir_p(proj)
  File.write(File.join(proj, "docker-compose.yml"), "services: {} # rubocop:disable Lint/EmptyBlock\n")
  proj
end

describe "docker_compose_v2_pull plugin" do
  it "fails when neither project_src nor definition is given" do
    result = PluginSpecHelper.run("docker_compose_v2_pull", {} of String => String)
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("one of the following is required")
  end

  # Issue #2507: _common_cli.py prepends docker_host|cli_context to the
  # merged mutually_exclusive list, and real checks that before
  # required_one_of, so this task reports the exclusion, not the missing
  # definition/project_src pair (live-verified against 2.21.6 +
  # community.docker 5.2.1).
  it "reports docker_host+cli_context instead of the required_one_of gate" do
    result = PluginSpecHelper.run("docker_compose_v2_pull", {
      "cli_context"  => "fsahnk",
      "docker_host"  => "hjxyri",
      "policy"       => "always",
      "project_name" => "uoinoh",
      "client_key"   => "/tmp/kpg-work/out3.cfg",
    })
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("parameters are mutually exclusive: docker_host|cli_context")
  end

  it "reports every failing mutual-exclusion group in merged-spec order" do
    result = PluginSpecHelper.run("docker_compose_v2_pull", {
      "docker_host"  => "hjxyri",
      "cli_context"  => "fsahnk",
      "definition"   => %({"services": {"foo": {"image": "alpine"}}}),
      "project_name" => "uoinoh",
      "project_src"  => "/tmp/kpg-work",
      "files"        => %(["compose.yaml"]),
    })
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal(
      "parameters are mutually exclusive: docker_host|cli_context, definition|project_src, definition|files")
  end

  it "reports the cert/key pair before the required_one_of gate" do
    result = PluginSpecHelper.run("docker_compose_v2_pull", {
      "client_key" => "/tmp/kpg-work/out3.cfg",
    })
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("parameters are required together: client_cert, client_key")
  end

  it "rejects an invalid policy choice before touching the CLI" do
    result = PluginSpecHelper.run("docker_compose_v2_pull", {
      "project_src" => "/tmp",
      "policy"      => "sometimes",
    })
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("value of policy must be one of: always, missing, got: sometimes")
  end

  it "fails with the Ansible module's project-dir message" do
    dir = PluginSpecHelper.tmp_path("dcv2p-nodir")
    FileUtils.mkdir_p(dir)
    stub = compose_pull_stub(dir, "", 0)
    missing = File.join(dir, "missing")
    result = PluginSpecHelper.run("docker_compose_v2_pull", {
      "project_src" => missing,
      "docker_cli"  => stub,
    })
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("\"#{missing}\" is not a directory")
  end

  it "fails with the Ansible module's missing-compose-file message" do
    dir = PluginSpecHelper.tmp_path("dcv2p-empty")
    proj = File.join(dir, "proj")
    FileUtils.mkdir_p(proj)
    stub = compose_pull_stub(dir, "", 0)
    result = PluginSpecHelper.run("docker_compose_v2_pull", {
      "project_src" => proj,
      "docker_cli"  => stub,
    })
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("\"#{proj}\" does not contain compose.yaml, compose.yml, docker-compose.yaml, or docker-compose.yml")
  end

  # The issue's regression: real runs `docker compose pull --dry-run --`
  # in check mode and fails the task on the CLI's own stderr events.
  it "runs a dry-run pull in check mode and registers real's failed shape" do
    dir = PluginSpecHelper.tmp_path("dcv2p-fail")
    FileUtils.mkdir_p(dir)
    proj = compose_pull_project(dir)
    stderr = " DRY-RUN MODE -  ghosts Pulling \n" \
             " DRY-RUN MODE -  ghosts Error authorization failed\n" \
             " DRY-RUN MODE -  ghosts  - Pull error for image: dustinupdyke/ghosts-shadows:latest \n" \
             "Error: executing docker compose pull --dry-run --: exit status 18\n"
    stub = compose_pull_stub(dir, stderr, 18)

    result = PluginSpecHelper.run("docker_compose_v2_pull", {
      "project_src"         => proj,
      "docker_cli"          => stub,
      "_ansible_check_mode" => "true",
    })

    result["failed"].as_bool.must_equal(true)
    # Under --check, a service's pull event counts as a change (real only
    # ignores those outside check mode, or with policy=missing).
    result["changed"].as_bool.must_equal(true)
    result["rc"].as_i.must_equal(18)
    result["cmd"].as_s.must_equal("#{stub} compose --ansi never --project-directory #{proj} pull --dry-run --")
    # Real's parser quirk: a line that no pattern matches while an error
    # event is live replaces that event's msg with the whole line.
    result["msg"].as_s.must_equal("Error when processing ghosts: authorization failed\n" \
                                  "Error: executing docker compose pull --dry-run --: exit status 18")
    result["actions"].as_a.must_equal([JSON.parse(%({"what":"service","id":"ghosts","status":"Pulling"}))])
    result["stderr"].as_s.must_equal(stderr)
    result["stderr_lines"].as_a.size.must_equal(4)
    result["stdout"].as_s.must_equal("")
    result["stdout_lines"].as_a.must_be_empty
    compose_pull_argv_log(dir).last.must_include(" compose --ansi never --project-directory #{proj} pull --dry-run --")
  end

  it "ignores service pull events outside check mode, so a warm pull reports no change" do
    dir = PluginSpecHelper.tmp_path("dcv2p-warm")
    FileUtils.mkdir_p(dir)
    proj = compose_pull_project(dir)
    stub = compose_pull_stub(dir, " ghosts Pulling \n ghosts Pulled \n", 0)

    result = PluginSpecHelper.run("docker_compose_v2_pull", {
      "project_src" => proj,
      "docker_cli"  => stub,
    })

    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    result["changed"].as_bool.must_equal(false)
    # The actions list still names the pull events - real only filters the
    # pull events out of has_changes, never out of extract_actions.
    result["actions"].as_a.map(&.as_h["id"].as_s).must_equal(["ghosts"])
    result["stderr"].as_s.must_equal(" ghosts Pulling \n ghosts Pulled \n")
    # cleanup_result drops the stream it was given nothing for.
    result.as_h.has_key?("stdout").must_equal(false)
    compose_pull_argv_log(dir).last.must_include(" pull --")
  end

  # Issue #2885: under `--progress json` the pull events are typed "Image
  # <ref>" rather than "Service <name>", and real's has_changes ignores
  # them by STATUS alone. A pull denied by the registry emits those events
  # and then fails before any image layer starts, so real reports changed
  # false while a type-scoped ignore counted the image event as a change.
  it "ignores image-typed pull events too, so a denied JSON pull reports no change" do
    dir = PluginSpecHelper.tmp_path("dcv2p-json-denied")
    FileUtils.mkdir_p(dir)
    proj = compose_pull_project(dir)
    stderr = [
      %({"id":"Image nginx:1.25.3","status":"Working","text":"Pulling"}),
      %({"id":"Image nginx:1.25.3","status":"Error","text":"Error","details":"pull access denied"}),
      %({"error":true,"message":"Error response from daemon: pull access denied"}),
    ].join("\n") + "\n"
    stub = compose_pull_stub(dir, stderr, 1, compose_version: "2.30.0")

    result = PluginSpecHelper.run("docker_compose_v2_pull", {
      "project_src" => proj,
      "docker_cli"  => stub,
    })

    result["failed"].as_bool.must_equal(true)
    result["changed"].as_bool.must_equal(false)
    result["actions"].as_a.map(&.as_h["status"].as_s).must_equal(["Pulling"])
  end

  it "turns a message-carrying image event into real's compose warning" do
    dir = PluginSpecHelper.tmp_path("dcv2p-warn")
    FileUtils.mkdir_p(dir)
    proj = compose_pull_project(dir)
    stub = compose_pull_stub(dir, " Image ghcr.io/krikri/thing:1 Interrupted\n", 0)

    result = PluginSpecHelper.run("docker_compose_v2_pull", {
      "project_src" => proj,
      "docker_cli"  => stub,
    })

    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    result["changed"].as_bool.must_equal(false)
    result["warnings"].as_a.map(&.as_s).must_equal(["Docker compose: image ghcr.io/krikri/thing:1: Interrupted"])
  end

  # Issue #2544: real matches a stderr line exactly as the CLI wrote it -
  # never colour-stripped - and reports every line no pattern matches as a
  # warning carrying the line's PYTHON repr. A podman `docker` shim
  # colours its own output even under --ansi never, so its lines are
  # unparsable for real (no event, but a warning); krikri used to strip
  # the escapes and parse them into events real never saw, silently.
  it "reports real's unparsable-line warnings for coloured stderr" do
    dir = PluginSpecHelper.tmp_path("dcv2p-colour")
    FileUtils.mkdir_p(dir)
    proj = compose_pull_project(dir)
    stderr = "\e[4m>>>> Executing external compose provider \"docker-compose\". <<<<\n" \
             "\e[0m Network kpg_default  Creating\n" \
             "not a compose event\n"
    stub = compose_pull_stub(dir, stderr, 0)

    result = PluginSpecHelper.run("docker_compose_v2_pull", {
      "project_src" => proj,
      "docker_cli"  => stub,
    })

    advice = ". Please check with the latest community.docker version, and if the problem still happens there, " \
             "please report this at https://github.com/ansible-collections/community.docker/issues/new?assignees=&labels=&projects=&template=bug_report.md"
    # No event: the coloured `Network ... Creating` line is not real's
    # change either, so changed stays false and actions stays empty.
    result["changed"].as_bool.must_equal(false)
    result["actions"].as_a.must_be_empty
    result["warnings"].as_a.map(&.as_s).must_equal([
      "Cannot parse event from line: '\\x1b[4m>>>> Executing external compose provider \"docker-compose\". <<<<'#{advice}",
      "Cannot parse event from line: '\\x1b[0m Network kpg_default  Creating'#{advice}",
      "Cannot parse event from line: 'not a compose event'#{advice}",
    ])
  end

  # The same warning in check mode: no line carries the DRY-RUN marker,
  # so a parsed event line is warned about as well.
  it "reports the missing dry-run marker on unmarked check-mode lines" do
    dir = PluginSpecHelper.tmp_path("dcv2p-dryrun-marker")
    FileUtils.mkdir_p(dir)
    proj = compose_pull_project(dir)
    stub = compose_pull_stub(dir, " ghosts Pulling \n", 0)

    result = PluginSpecHelper.run("docker_compose_v2_pull", {
      "project_src"         => proj,
      "docker_cli"          => stub,
      "_ansible_check_mode" => "true",
    })

    advice = ". Please check with the latest community.docker version, and if the problem still happens there, " \
             "please report this at https://github.com/ansible-collections/community.docker/issues/new?assignees=&labels=&projects=&template=bug_report.md"
    result["warnings"].as_a.map(&.as_s).must_equal([
      "Event line is missing dry-run mode marker: 'ghosts Pulling'#{advice}",
    ])
  end

  # Compose >= 2.29 reports progress as JSON events (--progress json), and
  # real parses those instead of the text output - the shape the round's
  # own hosts hit (issue #2502's second divergence: the same pull, JSON).
  it "parses JSON events on Compose >= 2.29 like real" do
    dir = PluginSpecHelper.tmp_path("dcv2p-json")
    FileUtils.mkdir_p(dir)
    proj = compose_pull_project(dir)
    # The JSON line itself carries the daemon's newlines escaped, so the
    # whole event stays one stderr line; the parsed message then holds
    # them as real newlines.
    error_block_json = "Error response from daemon: errors:\\ndenied: requested access to the resource is denied\\n" \
                       "unauthorized: authentication required"
    error_block = "Error response from daemon: errors:\ndenied: requested access to the resource is denied\n" \
                  "unauthorized: authentication required"
    stderr = [
      %({"id":"Image nginx:1.25.3","status":"Working","text":"Pulling"}),
      %({"id":"Image ghosts-shadows","status":"Working","text":"Pulling"}),
      %({"id":"Image ghosts-shadows","status":"Error","text":"Error","details":"errors:\\ndenied"}),
      %({"id":"Image ghosts-shadows","status":"Error","text":"Error","details":"error pulling image"}),
      %({"id":"Image ghosts","status":"Warning","text":"Interrupted"}),
      %({"error":true,"message":"#{error_block_json}"}),
    ].join("\n") + "\n"
    stub = compose_pull_stub(dir, stderr, 1, compose_version: "2.30.0")

    result = PluginSpecHelper.run("docker_compose_v2_pull", {
      "project_src"         => proj,
      "docker_cli"          => stub,
      "_ansible_check_mode" => "true",
    })

    result["failed"].as_bool.must_equal(true)
    result["rc"].as_i.must_equal(1)
    result["cmd"].as_s.must_equal("#{stub} compose --ansi never --progress json --project-directory #{proj} pull --dry-run --")
    result["actions"].as_a.map(&.as_h["id"].as_s).must_equal(["nginx:1.25.3", "ghosts-shadows"])
    result["msg"].as_s.must_equal("Error when processing image ghosts-shadows: Error\n" \
                                  "Error when processing image ghosts-shadows: Error\n" \
                                  "General error: #{error_block}")
    # Only the Warning-status event warns - the ones carrying a message in
    # their status field do not (real emits no warning for them).
    result["warnings"].as_a.map(&.as_s).must_equal(["Docker compose: image ghosts: Interrupted"])
  end

  it "passes policy and the optional flags through, then the services after --" do
    dir = PluginSpecHelper.tmp_path("dcv2p-flags")
    FileUtils.mkdir_p(dir)
    proj = compose_pull_project(dir)
    stub = compose_pull_stub(dir, "", 0, compose_version: "2.22.0")

    result = PluginSpecHelper.run("docker_compose_v2_pull", {
      "project_src"          => proj,
      "docker_cli"           => stub,
      "policy"               => "missing",
      "ignore_buildable"     => "true",
      "ignore_pull_failures" => "true",
      "include_deps"         => "true",
      "services"             => "web,db",
    })

    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true, result.to_json)
    compose_pull_argv_log(dir).last.must_include(
      "pull --policy missing --ignore-buildable --ignore-pull-failures --include-deps -- web db")
  end

  it "fails a non-default policy on Compose older than 2.22.0 with real's message" do
    dir = PluginSpecHelper.tmp_path("dcv2p-policy-gate")
    FileUtils.mkdir_p(dir)
    proj = compose_pull_project(dir)
    stub = compose_pull_stub(dir, "", 0, compose_version: "2.21.0")

    result = PluginSpecHelper.run("docker_compose_v2_pull", {
      "project_src" => proj,
      "docker_cli"  => stub,
      "policy"      => "missing",
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal(
      "A pull policy other than always is only supported since Docker Compose 2.22.0. #{stub} has version 2.21.0")
  end
end

# The machinery lives in PluginHelpers::ComposeV2BasePlugin, shared with
# docker_compose_v2 - the second call site gets the same failure shape
# (argv-joined cmd, derived *_lines, compose warnings) the pull specs
# above pin.
describe "docker_compose_v2 plugin (shared compose failure shape)" do
  it "registers argv, rc, stderr and its lines like real on a failed up" do
    dir = PluginSpecHelper.tmp_path("dcv2-shared-fail")
    FileUtils.mkdir_p(dir)
    proj = compose_pull_project(dir)
    stderr = " Image ghcr.io/krikri/thing:1 Interrupted\n" \
             "Error: exit status 1\n"
    stub = compose_pull_stub(dir, stderr, 1)

    result = PluginSpecHelper.run("docker_compose_v2", {
      "project_src" => proj,
      "docker_cli"  => stub,
    })

    result["failed"].as_bool.must_equal(true)
    result["rc"].as_i.must_equal(1)
    result["cmd"].as_s.must_include("#{stub} compose --ansi never --project-directory #{proj} up --detach")
    result["stderr_lines"].as_a.size.must_equal(2)
    result["warnings"].as_a.map(&.as_s).must_equal(["Docker compose: image ghcr.io/krikri/thing:1: Interrupted"])
    result["msg"].as_s.must_equal("General error: Error: exit status 1")
  end
end
