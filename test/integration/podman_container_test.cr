require "../minitest_helper"
require "../../src/krikri/playbook_parser"
require "../../src/krikri/plugin_manager"

# Pins plugins/podman_container.cr's ported surface (issue #1156,
# thulium_drake.gitea_runner's state=quadlet task) against real
# containers.podman 1.17.0's podman_container: AnsibleModule's
# argument validation, main()'s present/created-without-image check,
# and PodmanManager.__init__'s get_bin_path(executable, required=True)
# probe - the probe runs for EVERY state before any container/quadlet
# work, check mode or not, so a host without podman fails the task
# there in real. That failure is the whole observable surface the
# engine used to answer with a graceful unavailable-module
# "skipping:" plus the end-of-run engine-limit exit 4.
#
# The executable in the probe-failure specs is a name nothing ships,
# so the specs are host-independent: real fails identically on a host
# that has podman (get_bin_path is asked for the TASK's executable,
# not always "podman").
describe "podman_container plugin argument validation" do
  it "fails without name" do
    result = PluginSpecHelper.run("podman_container", {} of String => String)

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("missing required arguments: name")
  end

  it "fails an invalid state choice" do
    result = PluginSpecHelper.run("podman_container", {"name" => "krikri", "state" => "banana"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal(
      "value of state must be one of: absent, present, stopped, started, created, quadlet, got: banana")
  end

  it "rejects an unknown parameter with the spec-keys-then-aliases wording" do
    result = PluginSpecHelper.run("podman_container", {"name" => "krikri", "container_name" => "krikri"})

    result["failed"].as_bool.must_equal(true)
    str_starts_with?(result["msg"].as_s,
      "Unsupported parameters for (containers.podman.podman_container) module: container_name. " \
      "Supported parameters include: ").must_equal(true)
  end

  it "fails a non-boolean privileged with parameters.py wording" do
    result = PluginSpecHelper.run("podman_container", {"name" => "krikri", "privileged" => "banana"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include(
      "argument 'privileged' is of type str and we were unable to convert to bool: " \
      "The value 'banana' is not a valid boolean. Valid booleans include: ")
  end

  it "fails a non-integer retry with parameters.py wording" do
    result = PluginSpecHelper.run("podman_container", {"name" => "krikri", "retry" => "banana"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal(
      "argument 'retry' is of type str and we were unable to convert to int: " \
      "\"'banana'\" cannot be converted to an int")
  end

  it "fails no_hosts + etc_hosts (mutually exclusive)" do
    result = PluginSpecHelper.run("podman_container", {
      "name"      => "krikri",
      "no_hosts"  => "true",
      "etc_hosts" => "{}",
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("parameters are mutually exclusive: no_hosts|etc_hosts")
  end

  it "fails state present without an image before the executable probe" do
    # main()'s check runs before PodmanManager.__init__, so it fires
    # even when the executable is missing too - order pinned here via
    # a nonexistent executable that never gets probed.
    result = PluginSpecHelper.run("podman_container", {
      "name"       => "krikri",
      "state"      => "present",
      "executable" => "krikri-no-such-podman-binary",
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("State 'present' required image to be configured!")
  end

  it "fails the task with get_bin_path's message when the executable is missing (issue #1156)" do
    result = PluginSpecHelper.run("podman_container", {
      "name"       => "krikri",
      "image"      => "docker.io/gitea/act_runner:latest",
      "state"      => "quadlet",
      "executable" => "krikri-no-such-podman-binary",
    })

    result["failed"].as_bool.must_equal(true)
    result["changed"].as_bool.must_equal(false)
    str_starts_with?(result["msg"].as_s,
      "Failed to find required executable \"krikri-no-such-podman-binary\" in paths: ").must_equal(true)
  end

  # A YAML int past Int64 is a native Python int to real, and
  # containers.podman's check_type_int is Decimal-based, so validation
  # passes and the value reaches podman's own flag parsing - which rejects
  # the out-of-range value itself. krikri's private bare-regex copy rejected
  # the marked value instead (issue #1980). The probe below runs only after
  # every spec check, so reaching it proves the type check passed.
  it "accepts a marked bigint cpu_shares and reaches the executable probe (issue #1980)" do
    result = PluginSpecHelper.run("podman_container", {
      "name"       => "krikri",
      "image"      => "docker.io/gitea/act_runner:latest",
      "cpu_shares" => Krikri.bigint_sentinel("999999999999999999999999"),
      "executable" => "krikri-no-such-podman-binary",
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.wont_include("unable to convert")
    str_starts_with?(result["msg"].as_s,
      "Failed to find required executable \"krikri-no-such-podman-binary\" in paths: ").must_equal(true)
  end

  it "accepts the gitea_runner task's own parameter set (aliases included)" do
    # The role's task passes rm through its auto_remove alias and
    # volume through volumes - real converts both. With a deliberately
    # unresolvable executable the failure must be the get_bin_path
    # probe (which runs AFTER all validation in real), proving every
    # aliased parameter passed the spec - host-independent, since the
    # probe target is the task's own executable, not "podman".
    result = PluginSpecHelper.run("podman_container", {
      "name"            => "krikri",
      "image"           => "docker.io/gitea/act_runner:latest",
      "state"           => "quadlet",
      "auto_remove"     => "True",
      "privileged"      => "False",
      "volumes"         => "/tmp/krikri:/data",
      "quadlet_options" => "AutoUpdate=registry",
      "env"             => "{}",
      "executable"      => "krikri-no-such-podman-binary",
    })

    result["failed"].as_bool.must_equal(true)
    str_starts_with?(result["msg"].as_s,
      "Failed to find required executable \"krikri-no-such-podman-binary\" in paths: ").must_equal(true)
  end

  it "carries the installed payload's module_utils import deprecations on the failing result" do
    # Real records the module_utils import deprecations while LOADING the
    # payload's import chain - podman_container.py itself imports nothing
    # deprecated, its module_utils/podman/podman_container_lib.py opens
    # with the to_bytes/to_native pair - and a fail_json exit carries
    # them too. That pair was the whole remaining trailer of issue
    # #1156's compare. Fixture-scoped so it pins the payload shape on
    # every controller; a collection release that migrated the import
    # (containers.podman 1.21.x) warns nothing, which the scanner tests
    # in module_utils_import_deprecation_test.cr pin.
    root = PluginSpecHelper.tmp_path("podman-container-deprecation-fixture")
    base = File.join(root, "ansible_collections", "containers", "podman", "plugins")
    FileUtils.mkdir_p(File.join(base, "modules"))
    FileUtils.mkdir_p(File.join(base, "module_utils", "podman"))
    File.write(File.join(base, "modules", "podman_container.py"),
      "from ..module_utils.podman.podman_container_lib import PodmanManager\n")
    File.write(File.join(base, "module_utils", "podman", "podman_container_lib.py"),
      "from ansible.module_utils._text import to_bytes, to_native  # noqa: F402\n")

    result = PluginSpecHelper.run("podman_container", {
      # The executor's own wire field: the plugin's payload lookup is
      # keyed by the task's module spelling, and only the FQCN resolves
      # to the installed collection payload (a bare podman_container is
      # no builtin redirect).
      "_module_name" => "containers.podman.podman_container",
      "name"         => "krikri",
      "image"        => "docker.io/gitea/act_runner:latest",
      "state"        => "quadlet",
      "executable"   => "krikri-no-such-podman-binary",
    }, env: {"ANSIBLE_COLLECTIONS_PATH" => root})

    result["failed"].as_bool.must_equal(true)
    result["_ansible_core_deprecations"].as_a.map(&.as_s).must_equal([
      "Importing 'to_bytes' from 'ansible.module_utils._text' is deprecated. " \
      "This feature will be removed from ansible-core version 2.24. " \
      "Use ansible.module_utils.common.text.converters instead.",
      "Importing 'to_native' from 'ansible.module_utils._text' is deprecated. " \
      "This feature will be removed from ansible-core version 2.24. " \
      "Use ansible.module_utils.common.text.converters instead.",
    ])
    result["deprecations"].as_a.map { |entry| entry["msg"].as_s }.must_equal([
      "Importing 'to_bytes' from 'ansible.module_utils._text' is deprecated.",
      "Importing 'to_native' from 'ansible.module_utils._text' is deprecated.",
    ])
  end
end

describe "podman_container resolution" do
  it "resolves the FQCN to a real plugin, not an unimplemented-module warning" do
    playbook = Krikri::PlaybookParser.parse_string(
      "- name: issue 1156 repro play\n" \
      "  hosts: all\n" \
      "  tasks:\n" \
      "    - name: t\n" \
      "      containers.podman.podman_container:\n" \
      "        name: krikri\n" \
      "        image: docker.io/library/alpine:latest\n"
    )
    task = playbook.plays[0].tasks[0]
    task.module_name.must_equal("containers.podman.podman_container")
    task.unavailable_module.must_equal(nil)
    # parse-time validate() is the source of the "uses unimplemented
    # plugin" console warning - a ported module must not appear there.
    Krikri::PlaybookParser.validate(playbook).must_equal([] of String)
  end
end

# End-to-end check-mode shape of the issue itself: the task FATALS with
# the module's own failure (rc=2), the play stops for the host right
# there, and the run carries none of the old unavailable-module
# machinery (no skipping line, no engine-limit exit 4, no
# unimplemented-plugin warning).
describe "podman_container check-mode fatal shape (issue #1156)" do
  PROJECT_ROOT = File.expand_path("../..", __DIR__)
  BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")
  INVENTORY    = File.join(PROJECT_ROOT, "test", "fixtures", "inventory-explicit-localhost.ini")

  it "fatals on the missing executable, exits 2, and skips nothing" do
    playbook = File.tempname("podman-container-issue1156", ".yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: Ensure Podman container
            containers.podman.podman_container:
              name: gitea_runner
              image: docker.io/gitea/act_runner:latest
              state: quadlet
              executable: krikri-no-such-podman-binary
      YAML
    captured = IO::Memory.new
    status = Process.run(BINARY, ["--check", "-i", INVENTORY, playbook],
      output: captured, error: captured)
    output = captured.to_s

    status.success?.must_equal(false, output)
    status.exit_code.must_equal(2, output)
    output.must_include("TASK [Ensure Podman container]", output)
    output.must_include("Failed to find required executable", output)
    output.must_include("krikri-no-such-podman-binary", output)
    output.must_include("fatal: [localhost]: FAILED!", output)
    output.must_include("failed=1", output)
    output.must_include("skipped=0", output)
    output.wont_include("skipping: [localhost]", output)
    output.wont_include("uses unimplemented plugin", output)
    output.wont_include("unavailable modules", output)
  ensure
    File.delete(playbook) if playbook && File.exists?(playbook)
  end
end

private def write_podman_container_stub(dir : String) : String
  FileUtils.mkdir_p(dir)
  path = File.join(dir, "fake-podman")
  File.write(path, <<-PY)
    #!/usr/bin/env python3
    import sys, os, json
    base = os.path.dirname(os.path.abspath(__file__))
    state = os.path.join(base, "state")
    os.makedirs(state, exist_ok=True)
    args = sys.argv[1:]
    if args == ["--version"]:
        print("podman version 4.9.4"); sys.exit(0)
    if args[:2] == ["image", "exists"]:
        sys.exit(0)
    if args[:2] == ["image", "inspect"]:
        print(json.dumps([{"Id": "img-fixed", "Architecture": "amd64", "Labels": {}, "Digest": "sha256:abcd"}])); sys.exit(0)
    if args and args[0] == "generate":
        print("{}"); sys.exit(0)
    if args[:2] == ["container", "inspect"]:
        p = os.path.join(state, args[2] + ".json")
        if os.path.exists(p):
            print(json.dumps([json.load(open(p))])); sys.exit(0)
        print("Error: no such container", file=sys.stderr); sys.exit(125)
    if args[:1] == ["container"] and args[1] in ("run", "create"):
        name = args[args.index("--name") + 1]; img = args[-1]
        info = {"Name": name, "State": {"Running": args[1] == "run"}, "Image": "img-fixed",
                "Rootfs": "", "EffectiveCaps": ["CAP_CHOWN"],
                "HostConfig": {"AutoRemove": False, "ExtraHosts": []},
                "Config": {"Cmd": None, "Image": img, "Tty": False, "Labels": {},
                           "Annotations": {}, "CreateCommand": ["podman"] + args}}
        json.dump(info, open(os.path.join(state, name + ".json"), "w"))
        print(name); sys.exit(0)
    if args[:1] == ["container"] and args[1] == "rm":
        p = os.path.join(state, args[-1] + ".json")
        if os.path.exists(p): os.unlink(p)
        print(args[-1]); sys.exit(0)
    if args[:1] == ["container"] and args[1] in ("start", "stop", "restart"):
        name = args[-1]; p = os.path.join(state, name + ".json")
        info = json.load(open(p)); info["State"]["Running"] = args[1] in ("start", "restart")
        json.dump(info, open(p, "w")); print(name); sys.exit(0)
    sys.exit(0)
    PY
  File.chmod(path, 0o755)
  path
end

describe "podman_container result shapes and state machine" do
  it "creates, is idempotent, and removes with the module's result keys" do
    stub = write_podman_container_stub(PluginSpecHelper.tmp_path("pc-stub"))
    params = {
      "name"       => "pc1",
      "image"      => "alpine:3.20",
      "state"      => "started",
      "executable" => stub,
      "env"        => %({"A":"1"}),
    }
    created = PluginSpecHelper.run("podman_container", params)
    created["changed"].as_bool.must_equal(true)
    created["failed"].as_bool.must_equal(false)
    created["actions"].as_a.map(&.as_s).must_equal(["started pc1"])
    created["podman_actions"].as_a.map(&.as_s).must_equal(
      ["#{stub} run --name pc1 --env A=1 --detach=True alpine:3.20"])
    created["container"]["Name"].as_s.must_equal("pc1")
    created["stdout"].as_s.must_equal("pc1\n")
    created["stderr"].as_s.must_equal("")
    created["podman_systemd"].as_h.must_equal({} of String => JSON::Any)
    created["podman_quadlet"].as_s.must_equal(
      "[Container]\nContainerName=pc1\nEnvironment=A=1\nImage=alpine:3.20\n")
    key_order = created.as_h.keys
    changed_at = key_order.index("changed") || -1
    actions_at = key_order.index("actions") || -1
    container_at = key_order.index("container") || -1
    podman_actions_at = key_order.index("podman_actions") || -1
    stdout_at = key_order.index("stdout") || -1
    stderr_at = key_order.index("stderr") || -1
    assert(changed_at >= 0)
    assert(changed_at < actions_at)
    assert actions_at < container_at
    assert container_at < podman_actions_at
    assert podman_actions_at < stdout_at
    assert stdout_at < stderr_at

    again = PluginSpecHelper.run("podman_container", params)
    again["changed"].as_bool.must_equal(false)
    again["actions"].as_a.must_equal([] of JSON::Any)
    again["podman_actions"].as_a.must_equal([] of JSON::Any)

    removed = PluginSpecHelper.run("podman_container", {
      "name" => "pc1", "state" => "absent", "executable" => stub,
    })
    removed["changed"].as_bool.must_equal(true)
    removed["actions"].as_a.map(&.as_s).must_equal(["deleted pc1"])
    removed["container"].as_h.must_equal({} of String => JSON::Any)
    removed["podman_actions"].as_a.map(&.as_s).must_equal(["#{stub} rm --force pc1"])
    removed.as_h.has_key?("stdout").must_equal(false)
    removed.as_h.has_key?("podman_quadlet").must_equal(false)
  end

  it "records the action in check mode without running podman" do
    stub = write_podman_container_stub(PluginSpecHelper.tmp_path("pc-check"))
    result = PluginSpecHelper.run("podman_container", {
      "name"                => "cm1",
      "image"               => "alpine:3.20",
      "state"               => "started",
      "executable"          => stub,
      "env"                 => %({"A":"1"}),
      "_ansible_check_mode" => "true",
    })
    result["changed"].as_bool.must_equal(true)
    result["actions"].as_a.map(&.as_s).must_equal(["started cm1"])
    result["container"].as_h.must_equal({} of String => JSON::Any)
    result["podman_actions"].as_a.map(&.as_s).must_equal(
      ["#{stub} run --name cm1 --env A=1 --detach=True alpine:3.20"])
    result["stdout"].as_s.must_equal("")
  end

  it "reports the changed parameter in --diff mode and recreates the container" do
    stub = write_podman_container_stub(PluginSpecHelper.tmp_path("pc-diff"))
    PluginSpecHelper.run("podman_container", {
      "name" => "pd1", "image" => "alpine:3.20", "state" => "started",
      "executable" => stub, "env" => %({"A":"1"}),
    })
    result = PluginSpecHelper.run("podman_container", {
      "name" => "pd1", "image" => "alpine:3.20", "state" => "started",
      "executable" => stub, "env" => %({"A":"2"}), "_ansible_diff" => "true",
    })
    result["changed"].as_bool.must_equal(true)
    result["diff"]["before"].as_s.must_include("env - a=1")
    result["diff"]["after"].as_s.must_include("env - a=2")
    result["actions"].as_a.map(&.as_s).must_equal(["recreated pd1"])
    actions = result["podman_actions"].as_a.map(&.as_s)
    actions[0].must_equal("#{stub} stop pd1")
    actions[1].must_equal("#{stub} rm --force pd1")
    actions[2].must_equal("#{stub} run --name pd1 --env A=2 --detach=True alpine:3.20")
  end

  it "returns the module's failure shape when podman run fails" do
    dir = PluginSpecHelper.tmp_path("pc-fail")
    FileUtils.mkdir_p(dir)
    stub = File.join(dir, "fake-podman")
    File.write(stub, "#!/bin/sh\n" \
                     "case \"$1\" in --version) echo 'podman version 4.9.4';; " \
                     "image) exit 0;; container) echo runout; echo runerr >&2; exit 125;; esac\nexit 0\n")
    File.chmod(stub, 0o755)
    result = PluginSpecHelper.run("podman_container", {
      "name" => "pf1", "image" => "alpine:3.20", "state" => "started", "executable" => stub,
    })
    result["changed"].as_bool.must_equal(false)
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Container pf1 exited with code 125 when runed")
    result["stdout"].as_s.must_equal("runout\n")
    result["stderr"].as_s.must_equal("runerr\n")
  end

  it "masks secrets longest-first in podman_actions and podman_quadlet" do
    stub = write_podman_container_stub(PluginSpecHelper.tmp_path("pc-secret"))
    result = PluginSpecHelper.run("podman_container", {
      "name"                => "ps1",
      "image"               => "alpine:3.20",
      "state"               => "started",
      "executable"          => stub,
      "secrets"             => "s3cr3t,s3cr3t-long",
      "command"             => "echo s3cr3t-long",
      "_ansible_check_mode" => "true",
    })
    result["podman_actions"].as_a.map(&.as_s).must_equal(
      ["#{stub} run --name ps1 --secret ******** --secret ******** --detach=True alpine:3.20 echo ********"])
    result["podman_quadlet"].as_s.must_include("Secret=********\nSecret=********\n")
    result["podman_quadlet"].as_s.must_include("Exec=echo ********\n")
  end

  it "warns when both an option and its alias are set" do
    stub = write_podman_container_stub(PluginSpecHelper.tmp_path("pc-alias"))
    result = PluginSpecHelper.run("podman_container", {
      "name"                => "pa1",
      "image"               => "alpine:3.20",
      "state"               => "started",
      "executable"          => stub,
      "ports"               => "1:1",
      "published"           => "2:2",
      "_ansible_check_mode" => "true",
    })
    result["warnings"].as_a.map(&.as_s).must_equal([
      "Both option publish and its alias published are set.",
    ])
    result["podman_actions"].as_a.first.as_s.must_include("--publish 2:2")
  end
end

describe "podman_container validation edge shapes" do
  it "uses the list-choices wording for attach" do
    result = PluginSpecHelper.run("podman_container", {
      "name" => "p", "attach" => "stdout,banana",
    })
    result["msg"].as_s.must_equal(
      "value of attach must be one or more of: stdout, stderr, stdin. Got no match for: banana")
  end

  it "rejects a log_opt suboption with the suboption supported list" do
    result = PluginSpecHelper.run("podman_container", {
      "name" => "p", "log_opt" => %({"bogus":1}),
    })
    result["msg"].as_s.must_equal(
      "Unsupported parameters for (containers.podman.podman_container) module: log_opt.bogus. " \
      "Supported parameters include: max_size, path, tag.")
  end

  it "reports the bare check_type_dict wording for a non-dict log_opt string" do
    result = PluginSpecHelper.run("podman_container", {
      "log_opt" => "banana",
    })
    result["msg"].as_s.must_equal("dictionary requested, could not parse JSON or key=value")
  end

  it "reports a list under a dict option and a dict under a list option" do
    dict_in_list = PluginSpecHelper.run("podman_container", {
      "name"    => "p",
      "publish" => Krikri::NON_STRING_PARAM_PREFIX + %({"a":1}),
    })
    dict_in_list["msg"].as_s.must_equal(
      "argument 'publish' is of type dict and we were unable to convert to list: <class 'dict'> cannot be converted to a list")
    list_in_dict = PluginSpecHelper.run("podman_container", {
      "name" => "p",
      "env"  => Krikri::NON_STRING_PARAM_PREFIX + %(["a","b"]),
    })
    list_in_dict["msg"].as_s.must_equal(
      "argument 'env' is of type list and we were unable to convert to dict: <class 'list'> cannot be converted to a dict")
  end

  it "checks a null state choice and a null bool with a non-null default" do
    state_null = PluginSpecHelper.run_raw("podman_container", {
      "name"  => JSON::Any.new("p"),
      "state" => JSON::Any.new(nil),
    } of String => JSON::Any)
    state_null["msg"].as_s.must_equal(
      "value of state must be one of: absent, present, stopped, started, created, quadlet, got: ")
    detach_null = PluginSpecHelper.run_raw("podman_container", {
      "name"   => JSON::Any.new("p"),
      "detach" => JSON::Any.new(nil),
    } of String => JSON::Any)
    detach_null["msg"].as_s.must_equal(
      "argument 'detach' is of type NoneType and we were unable to convert to bool: <class 'NoneType'> cannot be converted to a bool")
  end
end
