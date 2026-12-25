require "../minitest_helper"
require "http/server"
require "../../src/krikri/plugin_helpers/docker_container_options"

# Regression coverage for the docker_container byte-for-byte parity audit
# (issue #3208): option preprocessing/order, validation precedence and
# messages, create payload shapes, crash-vs-fail_json shapes and the
# differences/diff assembly real community.docker 5.2.1 produces.
describe Krikri::PluginHelpers::DockerContainerOptions do
  alias ParityOpts = Krikri::PluginHelpers::DockerContainerOptions

  it "orders options like real's OPTIONS table" do
    ParityOpts::OPTIONS_ORDER.first(4).must_equal(["auto_remove", "blkio_weight", "capabilities", "cap_drop"])
    ParityOpts::OPTIONS_ORDER.index!("volume_binds").must_equal(ParityOpts::OPTIONS_ORDER.index!("volumes") + 1)
    ParityOpts::OPTIONS_ORDER.last(4).must_equal(["volume_binds", "exposed_ports", "publish_all_ports", "published_ports"])
  end

  it "formats Python str/repr spellings" do
    ParityOpts.python_str(JSON::Any.new(true)).must_equal("True")
    ParityOpts.python_str(JSON::Any.new(nil)).must_equal("None")
    ParityOpts.python_repr(JSON::Any.new(1.5)).must_equal("1.5")
    ParityOpts.python_repr(JSON::Any.new("3")).must_equal("'3'")
  end

  it "normalizes published port keys and sorts payload exposed ports numerically" do
    result = ParityOpts.preprocess_ports(["8080:80", "18080:18080", "82"], [] of String)
    result.bindings.keys.must_equal(["80", "18080", "82"])
    result.bindings["80"].first.as_h["HostPort"].as_s.must_equal("8080")
    result.exposed_for_payload.must_equal(["80/tcp", "82/tcp", "18080/tcp"])
  end

  it "matches real's exposed port parse error wording" do
    assert_raises_message(ParityOpts::Fail, "Cannot parse port 'abc': invalid literal for int() with base 10: 'abc'") do
      ParityOpts.preprocess_ports([] of String, ["abc"])
    end
    assert_raises_message(ParityOpts::Fail, "Cannot parse port range '90-80': start port must be smaller or equal to end port.") do
      ParityOpts.preprocess_ports([] of String, ["90-80"])
    end
  end

  it "builds mounts in real's shape and keeps expected key order" do
    items = [JSON::Any.new({
      "type"      => JSON::Any.new("bind"),
      "source"    => JSON::Any.new("/tmp"),
      "target"    => JSON::Any.new("/data"),
      "read_only" => JSON::Any.new(true),
    }), JSON::Any.new({
      "type"   => JSON::Any.new("volume"),
      "target" => JSON::Any.new("/vol"),
    })]
    result = ParityOpts.preprocess_mounts(items, [] of String, "/home/u", "/work")
    expected_first = result.expected[0].as_h
    expected_first.keys.must_equal(["type", "source", "target", "read_only"])
    create_first = result.mounts[0].as_h
    create_first.keys.must_equal(["Target", "Source", "Type", "ReadOnly"])
    create_second = result.mounts[1].as_h
    create_second["Source"].raw.must_be_nil
    create_second["ReadOnly"].raw.must_be_nil
  end

  it "matches real's mount type/option and tmpfs_options error wording" do
    bad_type = [JSON::Any.new({"target" => JSON::Any.new("/data"), "type" => JSON::Any.new("volume"), "propagation" => JSON::Any.new("private")})]
    assert_raises_message(ParityOpts::Fail, "propagation cannot be specified for mount \"/data\" of type \"volume\" (needs type \"bind\")") do
      ParityOpts.preprocess_mounts(bad_type, [] of String, "/home", "/")
    end
    multi = [JSON::Any.new({"target" => JSON::Any.new("/data"), "type" => JSON::Any.new("tmpfs"),
                            "tmpfs_options" => JSON::Any.new([JSON::Any.new({"a" => JSON::Any.new("b"), "c" => JSON::Any.new("d")})])})]
    assert_raises_message(ParityOpts::Fail, "tmpfs_options[1] of mount \"/data\" must be a one-element dictionary!") do
      ParityOpts.preprocess_mounts(multi, [] of String, "/home", "/")
    end
    bad_value = [JSON::Any.new({"target" => JSON::Any.new("/data"), "type" => JSON::Any.new("tmpfs"),
                                "tmpfs_options" => JSON::Any.new([JSON::Any.new({"a" => JSON::Any.new(true)})])})]
    assert_raises_message(ParityOpts::Fail, "value True in tmpfs_options[1] of mount \"/data\" must be a string or null/none!") do
      ParityOpts.preprocess_mounts(bad_value, [] of String, "/home", "/")
    end
  end

  it "rejects non-string env values with real's wording" do
    raw = %({"A": true})
    assert_raises_message(ParityOpts::Fail, "Non-string value found for env option. Ambiguous env options must be wrapped in quotes to avoid them being interpreted when directly specified in YAML, or explicitly converted to strings when the option is templated. Key: A") do
      ParityOpts.environment(raw, nil)
    end
  end

  it "compares dict values as sets of keys" do
    ParityOpts.compare_generic(JSON::Any.new({"a" => JSON::Any.new(1_i64)}), JSON::Any.new({"a" => JSON::Any.new(1_i64)}), "strict", "set").must_equal(true)
    ParityOpts.compare_generic(JSON::Any.new({"a" => JSON::Any.new(1_i64)}), JSON::Any.new({"b" => JSON::Any.new(1_i64)}), "strict", "set").must_equal(false)
  end

  it "reports missing and invalid env files like real" do
    missing = File.tempname("krikri-no-env", ".env")
    err = assert_raises(ParityOpts::Crash) do
      ParityOpts.parse_env_file(missing)
    end
    err.message.not_nil!.starts_with?("[Errno 2] No such file or directory: '#{missing}'").must_equal(true) # ameba:disable Lint/NotNil
    path = PluginSpecHelper.tmp_path("bad.env")
    File.write(path, "NOEQUALS\n")
    err2 = assert_raises(ParityOpts::DockerError) do
      ParityOpts.parse_env_file(path)
    end
    err2.message.not_nil!.must_equal("Invalid line in environment file #{path}:\nNOEQUALS") # ameba:disable Lint/NotNil
  end

  it "turns bad healthcheck durations/retries into real's shapes" do
    err = assert_raises(ParityOpts::Crash) do
      ParityOpts.healthcheck_create_dict(%({"test": ["CMD", "true"], "interval": "bogus"}))
    end
    err.message.must_equal("Invalid time duration - bogus")
    ParityOpts.healthcheck_create_dict(%({"test": ["CMD", "true"], "interval": "5s"})).not_nil!["Interval"].as_i64.must_equal(5_000_000_000) # ameba:disable Lint/NotNil
    ParityOpts.healthcheck_create_dict(%({"test": ""})).not_nil!["Test"].as_a.map(&.as_s).must_equal(["NONE"])                               # ameba:disable Lint/NotNil
  end

  it "normalizes healthcheck truthiness and nested test values like real" do
    nested = ParityOpts.healthcheck_create_dict(%({"test": {"a": [1, "x"], "b": null}})).not_nil! # ameba:disable Lint/NotNil
    nested["Test"].as_a.map(&.as_s).must_equal(["CMD-SHELL", "{'a': [1, 'x'], 'b': None}"])
    none = ParityOpts.healthcheck_create_dict(%({"test": "", "test_cli_compatible": true})).not_nil! # ameba:disable Lint/NotNil
    none["Test"].as_a.map(&.as_s).must_equal(["NONE"])
    zero_test = ParityOpts.healthcheck_create_dict(%({"test": 0})).not_nil! # ameba:disable Lint/NotNil
    zero_test["Test"].as_a.map(&.as_s).must_equal(["NONE"])
    omitted = ParityOpts.healthcheck_create_dict(%({"test": ["CMD", "true"], "retries": 0, "interval": "0s"})).not_nil! # ameba:disable Lint/NotNil
    omitted.keys.must_equal(["Test"])
  end

  it "uses Python str spellings for non-string list elements" do
    ParityOpts.list_param(%([1, true, null])).must_equal(["1", "True", "None"])
    ParityOpts.preprocess_tmpfs(["/run", "True"]).must_equal({"/run" => "", "True" => ""})
    ParityOpts.preprocess_ulimits(["nofile:1024:2048", "nproc:512", "bad"]).map { |entry| entry.as_h.keys.to_a }.must_equal([["Name", "Soft", "Hard"], ["Name", "Soft", "Hard"], [] of String])
  end

  it "preserves non-string inner capability entries in device_requests" do
    items = [JSON::Any.new({"driver" => JSON::Any.new("nvidia"), "capabilities" => JSON.parse(%([["x", 1, true]]))})]
    entry = ParityOpts.preprocess_device_requests(items)[0]
    entry.as_h.keys.to_a.must_equal(["Driver", "Count", "DeviceIDs", "Capabilities", "Options"])
    entry["Capabilities"].as_a[0].as_a[1].as_i64.must_equal(1_i64)
    entry["Capabilities"].as_a[0].as_a[2].as_bool.must_equal(true)
  end
end

private DOCKER_PARITY_VERSION = %({"ApiVersion":"1.41","MinAPIVersion":"1.12","Version":"24.0.9","Os":"linux","Arch":"amd64"})
private DOCKER_PARITY_IMAGE   = %({"Id":"sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","RepoTags":["docker.io/library/alpine:latest"],"RepoDigests":[],"Created":"2026-01-01T00:00:00.000000000Z","Architecture":"amd64","Os":"linux","Config":{"Env":["PATH=/usr/bin"],"Cmd":null,"Image":"docker.io/library/alpine:latest","WorkingDir":"","Entrypoint":null,"Labels":{},"ExposedPorts":null}})
private DOCKER_PARITY_INSPECT = <<-JSON
  {
    "Id": "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
    "Image": "sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
    "Name": "/fb3208-wire",
    "State": {"Status": "running", "Running": true, "Paused": false},
    "Config": {
      "Hostname": "orig", "Domainname": "", "User": "", "AttachStdin": false,
      "AttachStdout": false, "AttachStderr": false, "Tty": false, "OpenStdin": false,
      "StdinOnce": false, "Env": ["A=1", "PATH=/usr/bin"], "Cmd": ["sleep", "60"],
      "Image": "docker.io/library/alpine:latest", "Volumes": null, "WorkingDir": "/tmp",
      "Entrypoint": [], "Labels": {"l1": "v1"}, "ExposedPorts": null
    },
    "HostConfig": {
      "NetworkMode": "bridge", "Binds": null, "PortBindings": {}, "Memory": 104857600,
      "RestartPolicy": {"Name": "no", "MaximumRetryCount": 0}
    }
  }
  JSON
private DOCKER_PARITY_LIST = %([{"Id":"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb","Names":["/fb3208-wire"],"Image":"docker.io/library/alpine:latest","ImageID":"sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","Command":"sleep 60","Created":1768211999,"Ports":[],"Labels":{},"State":"running","Status":"Up","HostConfig":{"NetworkMode":"bridge"},"NetworkSettings":{"Networks":{"bridge":{}}},"Mounts":[]}])

private DOCKER_PARITY_SERVER = HTTP::Server.new do |context|
  response = context.response
  response.headers["Content-Type"] = "application/json"
  path = context.request.path
  case
  when path == "/version"
    response.print(DOCKER_PARITY_VERSION)
  when path == "/containers/json"
    response.print("[]")
  when path.matches?(%r{\A/images/.+/json\z})
    response.print(DOCKER_PARITY_IMAGE)
  else
    response.status_code = 404
    response.print(%({"message":"spec: no route for #{path}"}))
  end
end
private DOCKER_PARITY_ADDRESS = DOCKER_PARITY_SERVER.bind_unused_port
spawn { DOCKER_PARITY_SERVER.listen }

private DOCKER_PARITY_INFO = %({"OSType":"linux","Architecture":"x86_64","ServerVersion":"24.0.9"})

private DOCKER_PARITY_EXISTING_SERVER = HTTP::Server.new do |context|
  response = context.response
  response.headers["Content-Type"] = "application/json"
  path = context.request.path
  case
  when path == "/version"
    response.print(DOCKER_PARITY_VERSION)
  when path == "/containers/json"
    response.print(DOCKER_PARITY_LIST)
  when path == "/info"
    # A real daemon always answers /info, and the platform comparison reads it.
    response.print(DOCKER_PARITY_INFO)
  when path.matches?(%r{\A/networks\z})
    response.print(%([{"Id":"cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc","Name":"fb3208-net","Driver":"bridge","Options":{}}]))
  when path.matches?(%r{\A/containers/[^/]+/json\z})
    response.print(DOCKER_PARITY_INSPECT)
  when path.matches?(%r{\A/images/.+/json\z})
    response.print(DOCKER_PARITY_IMAGE)
  else
    response.status_code = 404
    response.print(%({"message":"spec: no route for #{path}"}))
  end
end
private DOCKER_PARITY_EXISTING_ADDRESS = DOCKER_PARITY_EXISTING_SERVER.bind_unused_port
spawn { DOCKER_PARITY_EXISTING_SERVER.listen }

private def docker_parity_params(extra : Hash(String, String) = {} of String => String) : Hash(String, String)
  {
    "name"        => "fb3208-wire",
    "image"       => "docker.io/library/alpine:latest",
    "command"     => "sleep 60",
    "pull"        => "never",
    "docker_host" => "tcp://127.0.0.1:#{DOCKER_PARITY_ADDRESS.port}",
  }.merge(extra)
end

private def docker_parity_existing_params(extra : Hash(String, String) = {} of String => String) : Hash(String, String)
  docker_parity_params({"_ansible_check_mode" => "true", "_ansible_diff" => "true", "docker_host" => "tcp://127.0.0.1:#{DOCKER_PARITY_EXISTING_ADDRESS.port}"}).merge(extra)
end

describe "docker_container parity: validation and create shapes" do
  it "validates nested suboptions before contacting the daemon" do
    dead = {"docker_host" => "unix:///tmp/krikri-no-such-sock", "name" => "x", "image" => "docker.io/library/alpine:latest", "pull" => "never"}
    r1 = PluginSpecHelper.run("docker_container", dead.merge({"mounts" => %([{"target": "/data", "type": "bogus"}])}))
    r1["msg"].as_s.must_equal("value of type must be one of: bind, volume, tmpfs, npipe, cluster, image, got: bogus found in mounts")
    r2 = PluginSpecHelper.run("docker_container", dead.merge({"healthcheck" => %({"test": ["CMD", "true"], "retries": "abc"})}))
    r2["msg"].as_s.must_equal("argument 'retries' is of type str found in 'healthcheck'. and we were unable to convert to int: \"'abc'\" cannot be converted to an int")
    r3 = PluginSpecHelper.run("docker_container", dead.merge({"mounts" => %([{"target": "/data", "type": "tmpfs", "tmpfs_options": ["strict"]}])}))
    r3["msg"].as_s.must_equal("Elements value for option 'tmpfs_options' found in 'mounts' is of type str and we were unable to convert to dict: dictionary requested, could not parse JSON or key=value")
  end

  it "rejects labels/env/exposed values and comparisons with real's wording" do
    labels = PluginSpecHelper.run("docker_container", docker_parity_params({"labels" => %({"foo": true})}))
    labels["msg"].as_s.must_equal("The value True for 'foo' of labels is not a string or something than can be safely converted to a string!")
    env = PluginSpecHelper.run("docker_container", docker_parity_params({"env" => %({"A": true})}))
    env["msg"].as_s.starts_with?("Non-string value found for env option.").must_equal(true)
    exposed = PluginSpecHelper.run("docker_container", docker_parity_params({"exposed_ports" => "abc"}))
    exposed["msg"].as_s.must_equal("Cannot parse port 'abc': invalid literal for int() with base 10: 'abc'")
    comp = PluginSpecHelper.run("docker_container", docker_parity_params({"comparisons" => %({"cleanup": "strict"})}))
    comp["msg"].as_s.must_equal("Unknown module option 'cleanup' in comparisons dict!")
    pull = PluginSpecHelper.run("docker_container", docker_parity_params({"pull" => "true"}))
    pull["msg"].as_s.must_equal("value of pull must be one of: never, missing, always, True, False, got: true")
  end

  it "reports min-API-version gates like real" do
    nets = PluginSpecHelper.run("docker_container", docker_parity_params({"networks" => %([{"name": "n", "mac_address": "92-d0-c6-0a-29-33"}])}))
    nets["msg"].as_s.must_equal("Docker API version is 1.41. Minimum version required is 1.44 to set networks.mac_address option.")
    mounts = PluginSpecHelper.run("docker_container", docker_parity_params({"mounts" => %([{"target": "/data", "type": "bind", "source": "/tmp", "create_mountpoint": true}])}))
    mounts["msg"].as_s.must_equal("Docker API version is 1.41. Minimum version required is 1.42 to set mounts.create_mountpoint option.")
  end

  it "renders bad healthcheck duration and bad ulimits as module crashes" do
    hc = PluginSpecHelper.run("docker_container", docker_parity_params({"healthcheck" => %({"test": ["CMD", "true"], "interval": "bogus"})}))
    hc["msg"].as_s.must_equal("Task failed: Module failed: Invalid time duration - bogus")
    ul = PluginSpecHelper.run("docker_container", docker_parity_params({"ulimits" => %(["nofile:abc:abc"])}))
    ul["msg"].as_s.must_equal("Task failed: Module failed: invalid literal for int() with base 10: 'abc'")
  end

  it "orders create_params/stdio/mounts/ports like real" do
    result = PluginSpecHelper.run("docker_container", docker_parity_params({
      "_ansible_check_mode" => "true",
      "command"             => "[\"sleep\", \"60\"]",
      "detach"              => "false",
      "interactive"         => "false",
      "ports"               => "[\"8080:80\"]",
      "mounts"              => %([{"type": "bind", "source": "/tmp", "target": "/data", "read_only": true}]),
      "memory"              => "100M",
    }))
    result["failed"].as_bool.must_equal(false)
    params = result["actions"].as_a[0]["create_parameters"]
    params.as_h.keys.to_a.must_equal([
      "Cmd", "AttachStdout", "AttachStderr", "AttachStdin", "StdinOnce", "OpenStdin",
      "Image", "HostConfig", "ExposedPorts",
    ])
    params["AttachStdout"].as_bool.must_equal(true)
    params["OpenStdin"].as_bool.must_equal(false)
    params.as_h.has_key?("Volumes").must_equal(false)
    params["HostConfig"]["Memory"].as_i64.must_equal(104_857_600_i64)
    params["HostConfig"].as_h.keys.to_a.must_equal(["Memory", "Mounts", "PortBindings"])
    mount = params["HostConfig"]["Mounts"].as_a[0]
    mount.as_h.keys.to_a.must_equal(["Target", "Source", "Type", "ReadOnly"])
    mount["Source"].as_s.must_equal("/tmp")
    params["HostConfig"]["PortBindings"].as_h.keys.to_a.must_equal(["80/tcp"])
    params["ExposedPorts"].as_h.keys.to_a.must_equal(["80/tcp"])
  end

  it "keeps explicit default_host_ip values verbatim (no IPv6 bracket wrap)" do
    result = PluginSpecHelper.run("docker_container", docker_parity_params({
      "_ansible_check_mode" => "true",
      "published_ports"     => %(["18098:80"]),
      "default_host_ip"     => "::1",
    }))
    params = result["actions"].as_a[0]["create_parameters"]
    params["HostConfig"]["PortBindings"]["80/tcp"].as_a[0]["HostIp"].as_s.must_equal("::1")
  end

  it "warns and keeps log_options strings in one place" do
    result = PluginSpecHelper.run("docker_container", docker_parity_params({
      "_ansible_check_mode" => "true",
      "log_driver"          => "json-file",
      "log_opt"             => %({"max-file": 3}),
    }))
    result["warnings"].as_a.map(&.as_s).must_equal(["Non-string value found for log_options option 'max-file'. The value is automatically converted to '3'. If this is not correct, or you want to avoid such warnings, please quote the value, or explicitly convert the values to strings when templating them."])
    params = result["actions"].as_a[0]["create_parameters"]
    params["HostConfig"]["LogConfig"]["Config"]["max-file"].as_s.must_equal("3")
  end
end

describe "docker_container parity: existing-container differences" do
  it "merges updatable differences on recreate and orders diff keys like real" do
    result = PluginSpecHelper.run("docker_container", docker_parity_existing_params({
      "env"            => %({"A": "2"}),
      "memory"         => "200M",
      "restart_policy" => "always",
    }))
    result["failed"].as_bool.must_equal(false)
    diff = result["diff"].as_h
    diff.keys.to_a.must_equal(["differences", "before", "after"])
    diff["differences"].as_a.map(&.as_h.keys.first).must_equal(["env", "memory", "restart_policy"])
    env_diff = diff["differences"].as_a[0]["env"]
    env_diff["parameter"].as_a.map(&.as_s).must_equal(["A=2", "PATH=/usr/bin"])
    env_diff["container"].as_a.map(&.as_s).must_equal(["A=1", "PATH=/usr/bin"])
  end

  it "compares volumes as a set of keys and volume_binds separately" do
    result = PluginSpecHelper.run("docker_container", docker_parity_existing_params({
      "volumes" => %(["/tmp:/data:ro", "/dataanon"]),
    }))
    result["failed"].as_bool.must_equal(false)
    names = result["diff"]["differences"].as_a.map { |e| e.as_h.keys.first }
    names.must_equal(["volumes", "volume_binds"])
    result["diff"]["differences"].as_a[1]["volume_binds"]["parameter"].as_a.map(&.as_s).must_equal(["/tmp:/data:ro"])
  end

  it "compares the network_mode derived from networks_cli_compatible" do
    result = PluginSpecHelper.run("docker_container", docker_parity_existing_params({
      "networks" => %([{"name": "fb3208-net"}]),
    }))
    result["failed"].as_bool.must_equal(false)
    result["changed"].as_bool.must_equal(true)
    result["diff"]["differences"].as_a[0].as_h.keys.first.must_equal("network_mode")
    result["diff"]["differences"].as_a[0]["network_mode"]["parameter"].as_s.must_equal("fb3208-net")
    result["diff"]["differences"].as_a[0]["network_mode"]["container"].as_s.must_equal("bridge")
  end

  it "treats a matching platform as unchanged" do
    result = PluginSpecHelper.run("docker_container", docker_parity_existing_params({"platform" => "linux/amd64"}))
    result["failed"].as_bool.must_equal(false)
    result["changed"].as_bool.must_equal(false)
    result["actions"].as_a.must_be_empty
  end

  it "skips limit update changes in check mode but keeps the diff" do
    result = PluginSpecHelper.run("docker_container", docker_parity_existing_params({"memory" => "200M"}))
    result["failed"].as_bool.must_equal(false)
    result["changed"].as_bool.must_equal(false)
    result["actions"].as_a.must_be_empty
    result["diff"]["before"]["memory"].as_i64.must_equal(104_857_600_i64)
    result["diff"]["after"]["memory"].as_i64.must_equal(209_715_200_i64)
  end
end

private DETACH_PARITY_RUNNING = [false]
private DETACH_PARITY_INSPECT = <<-JSON
  {
    "Id": "dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd",
    "Image": "sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
    "Name": "/fb3208-wire",
    "State": {"Status": "created", "Running": false, "Paused": false},
    "Config": {
      "Hostname": "orig", "Domainname": "", "User": "", "AttachStdin": false,
      "AttachStdout": false, "AttachStderr": false, "Tty": true, "OpenStdin": false,
      "StdinOnce": false, "Env": ["PATH=/usr/bin"], "Cmd": ["sh", "-c", "echo bad; exit 5"],
      "Image": "docker.io/library/alpine:latest", "Volumes": null, "WorkingDir": "",
      "Entrypoint": [], "Labels": {}
    },
    "HostConfig": {
      "NetworkMode": "bridge", "Binds": [], "PortBindings": {}, "Memory": 0,
      "LogConfig": {"Type": "json-file", "Config": null},
      "RestartPolicy": {"Name": "no", "MaximumRetryCount": 0}
    }
  }
  JSON

private DETACH_PARITY_SERVER = HTTP::Server.new do |context|
  response = context.response
  path = context.request.path
  response.headers["Content-Type"] = "application/json"
  case
  when path == "/version"
    response.print(DOCKER_PARITY_VERSION)
  when path == "/containers/json"
    response.print("[]")
  when path.matches?(%r{\A/images/.+/json\z})
    response.print(DOCKER_PARITY_IMAGE)
  when path == "/containers/create"
    DETACH_PARITY_RUNNING[0] = false
    response.print(%({"Id":"dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd"}))
  when path.matches?(%r{\A/containers/[^/]+/start\z})
    DETACH_PARITY_RUNNING[0] = true
    response.status_code = 204
  when path.matches?(%r{\A/containers/[^/]+/wait\z})
    DETACH_PARITY_RUNNING[0] = false
    response.print(%({"StatusCode":5}))
  when path.matches?(%r{\A/containers/[^/]+/logs\z})
    response.print("bad\n")
  when path.matches?(%r{\A/containers/[^/]+/json\z})
    inspect_json = JSON.parse(DETACH_PARITY_INSPECT)
    if DETACH_PARITY_RUNNING[0]
      state = inspect_json["State"].as_h
      state["Status"] = JSON::Any.new("running")
      state["Running"] = JSON::Any.new(true)
    end
    response.print(inspect_json.to_json)
  else
    response.status_code = 404
    response.print(%({"message":"spec: no route for #{path}"}))
  end
end
private DETACH_PARITY_ADDRESS = DETACH_PARITY_SERVER.bind_unused_port
spawn { DETACH_PARITY_SERVER.listen }

describe "docker_container parity: detach=false exit status failure" do
  it "reports a nonzero exit status as failed with the container output as msg" do
    result = PluginSpecHelper.run("docker_container", {
      "name"        => "fb3208-wire",
      "image"       => "docker.io/library/alpine:latest",
      "command"     => "sh -c 'echo bad; exit 5'",
      "pull"        => "never",
      "detach"      => "false",
      "debug"       => "true",
      "docker_host" => "tcp://127.0.0.1:#{DETACH_PARITY_ADDRESS.port}",
    })
    result["changed"].as_bool.must_equal(true)
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("bad\n")
    result["status"].as_i64.must_equal(5_i64)
    result["container"]["Output"].as_s.must_equal("bad\n")
    result.as_h.keys.to_a.must_equal(["changed", "actions", "status", "diff", "container", "failed", "exception", "msg"])
  end
end

private DOCKER_PARITY_OPTIONS_VERSION = %({"ApiVersion":"1.44","MinAPIVersion":"1.12","Version":"24.0.9","Os":"linux","Arch":"amd64"})

private DOCKER_PARITY_OPTIONS_SERVER = HTTP::Server.new do |context|
  response = context.response
  response.headers["Content-Type"] = "application/json"
  path = context.request.path
  case
  when path == "/version"
    response.print(DOCKER_PARITY_OPTIONS_VERSION)
  when path == "/containers/json"
    response.print("[]")
  when path.matches?(%r{\A/images/.+/json\z})
    response.print(DOCKER_PARITY_IMAGE)
  else
    response.status_code = 404
    response.print(%({"message":"spec: no route for #{path}"}))
  end
end
private DOCKER_PARITY_OPTIONS_ADDRESS = DOCKER_PARITY_OPTIONS_SERVER.bind_unused_port
spawn { DOCKER_PARITY_OPTIONS_SERVER.listen }

private def docker_parity_options_params(extra : Hash(String, String) = {} of String => String) : Hash(String, String)
  docker_parity_params({
    "_ansible_check_mode" => "true",
    "docker_host"         => "tcp://127.0.0.1:#{DOCKER_PARITY_OPTIONS_ADDRESS.port}",
  }).merge(extra)
end

private def parity_create_parameters(result : JSON::Any) : JSON::Any
  result["failed"].as_bool.must_equal(false)
  action = result["actions"].as_a.find { |entry| entry.as_h.has_key?("create_parameters") }
  raise "no create action in #{result}" unless action
  action["create_parameters"]
end

private def parity_recreate(extra : Hash(String, String), field : String) : {JSON::Any, JSON::Any}
  result = PluginSpecHelper.run("docker_container", docker_parity_existing_params(extra))
  result["failed"].as_bool.must_equal(false)
  result["changed"].as_bool.must_equal(true)
  result["actions"].as_a.any? { |entry| entry.as_h.has_key?("create_parameters") }.must_equal(true)
  result["actions"].as_a.none? { |entry| entry.as_h.has_key?("update_parameters") }.must_equal(true)
  names = result["diff"]["differences"].as_a.map { |entry| entry.as_h.keys.first }
  names.includes?(field).must_equal(true)
  {result, parity_create_parameters(result)}
end

describe "docker_container parity: option payload matrix" do
  it "orders combined create payload and HostConfig keys like real" do
    result = PluginSpecHelper.run("docker_container", docker_parity_options_params({
      "healthcheck"     => %({"test":["CMD","true"],"interval":"1m30s","timeout":"10s","start_period":"30s","start_interval":"2s","retries":3}),
      "device_requests" => %([{"driver":"nvidia","count":1,"device_ids":["0"],"capabilities":[["gpu"]],"options":{"x":"y"}}]),
      "ulimits"         => %(["nofile:1024:2048","nproc:512"]),
      "sysctls"         => %({"net.ipv4.ip_forward":1,"vm.x":true}),
      "tmpfs"           => %(["/run:rw,noexec","/anon"]),
      "security_opts"   => %(["no-new-privileges:true"]),
      "capabilities"    => %(["NET_ADMIN"]),
      "cap_drop"        => %(["MKNOD"]),
      "log_driver"      => "json-file",
      "log_options"     => %({"max-size":"10m","max-file":3}),
      "restart_policy"  => "on-failure",
      "restart_retries" => "5",
    }))
    params = parity_create_parameters(result)
    params.as_h.keys.to_a.must_equal(["HostConfig", "Cmd", "AttachStdout", "AttachStderr", "AttachStdin", "StdinOnce", "OpenStdin", "Healthcheck", "Image", "ExposedPorts"])
    host = params["HostConfig"]
    host.as_h.keys.to_a.must_equal(["CapAdd", "CapDrop", "DeviceRequests", "LogConfig", "RestartPolicy", "SecurityOpt", "Sysctls", "Tmpfs", "Ulimits"])
    host["CapAdd"].as_a.map(&.as_s).must_equal(["NET_ADMIN"])
    host["CapDrop"].as_a.map(&.as_s).must_equal(["MKNOD"])
    device = host["DeviceRequests"].as_a[0]
    device.as_h.keys.to_a.must_equal(["Driver", "Count", "DeviceIDs", "Capabilities", "Options"])
    device["Driver"].as_s.must_equal("nvidia")
    device["Count"].as_i64.must_equal(1_i64)
    device["DeviceIDs"].as_a.map(&.as_s).must_equal(["0"])
    device["Capabilities"].as_a[0].as_a.map(&.as_s).must_equal(["gpu"])
    device["Options"].as_h["x"].as_s.must_equal("y")
    log_config = host["LogConfig"]
    log_config.as_h.keys.to_a.must_equal(["Type", "Config"])
    log_config["Type"].as_s.must_equal("json-file")
    log_config["Config"].as_h.keys.to_a.must_equal(["max-size", "max-file"])
    log_config["Config"]["max-size"].as_s.must_equal("10m")
    log_config["Config"]["max-file"].as_s.must_equal("3")
    restart = host["RestartPolicy"]
    restart.as_h.keys.to_a.must_equal(["Name", "MaximumRetryCount"])
    restart["Name"].as_s.must_equal("on-failure")
    restart["MaximumRetryCount"].as_i64.must_equal(5_i64)
    host["SecurityOpt"].as_a.map(&.as_s).must_equal(["no-new-privileges:true"])
    sysctls = host["Sysctls"]
    sysctls.as_h.keys.to_a.must_equal(["net.ipv4.ip_forward", "vm.x"])
    sysctls["net.ipv4.ip_forward"].as_s.must_equal("1")
    sysctls["vm.x"].as_s.must_equal("True")
    tmpfs = host["Tmpfs"]
    tmpfs.as_h.keys.to_a.must_equal(["/run", "/anon"])
    tmpfs["/run"].as_s.must_equal("rw,noexec")
    tmpfs["/anon"].as_s.must_equal("")
    ulimits = host["Ulimits"].as_a
    ulimits[0].as_h.keys.to_a.must_equal(["Name", "Soft", "Hard"])
    ulimits[0]["Name"].as_s.must_equal("nofile")
    ulimits[0]["Soft"].as_i64.must_equal(1024_i64)
    ulimits[0]["Hard"].as_i64.must_equal(2048_i64)
    ulimits[1]["Name"].as_s.must_equal("nproc")
    ulimits[1]["Soft"].as_i64.must_equal(512_i64)
    ulimits[1]["Hard"].as_i64.must_equal(512_i64)
    healthcheck = params["Healthcheck"]
    healthcheck.as_h.keys.to_a.must_equal(["Test", "Interval", "Timeout", "StartPeriod", "StartInterval", "Retries"])
    healthcheck["Test"].as_a.map(&.as_s).must_equal(["CMD", "true"])
    healthcheck["Interval"].as_i64.must_equal(90_000_000_000_i64)
    healthcheck["Timeout"].as_i64.must_equal(10_000_000_000_i64)
    healthcheck["StartPeriod"].as_i64.must_equal(30_000_000_000_i64)
    healthcheck["StartInterval"].as_i64.must_equal(2_000_000_000_i64)
    healthcheck["Retries"].as_i64.must_equal(3_i64)
  end

  it "wraps string healthcheck tests and omits falsy timing fields" do
    result = PluginSpecHelper.run("docker_container", docker_parity_options_params({
      "healthcheck" => %({"test":"curl -f http://x","interval":"0s","retries":0}),
    }))
    healthcheck = parity_create_parameters(result)["Healthcheck"]
    healthcheck.as_h.keys.to_a.must_equal(["Test"])
    healthcheck["Test"].as_a.map(&.as_s).must_equal(["CMD-SHELL", "curl -f http://x"])
  end

  it "normalizes device_requests capabilities and list suboptions" do
    result = PluginSpecHelper.run("docker_container", docker_parity_options_params({
      "device_requests" => %([{"capabilities":["a,b",["x",1,true],1],"device_ids":"0,1","driver":123}]),
    }))
    entry = parity_create_parameters(result)["HostConfig"]["DeviceRequests"].as_a[0]
    entry["Driver"].as_s.must_equal("123")
    entry["Count"].raw.must_be_nil
    entry["DeviceIDs"].as_a.map(&.as_s).must_equal(["0", "1"])
    caps = entry["Capabilities"].as_a
    caps[0].as_a.map(&.as_s).must_equal(["a", "b"])
    caps[1].as_a[1].as_i64.must_equal(1_i64)
    caps[1].as_a[2].as_bool.must_equal(true)
    caps[2].as_a.map(&.as_s).must_equal(["1"])
    entry["Options"].raw.must_be_nil
  end

  it "normalizes ulimits two- and three-part forms" do
    result = PluginSpecHelper.run("docker_container", docker_parity_options_params({
      "ulimits" => %(["nofile:1024:2048","nproc:512","bad"]),
    }))
    ulimits = parity_create_parameters(result)["HostConfig"]["Ulimits"].as_a
    ulimits[0].as_h.keys.to_a.must_equal(["Name", "Soft", "Hard"])
    ulimits[0]["Name"].as_s.must_equal("nofile")
    ulimits[0]["Soft"].as_i64.must_equal(1024_i64)
    ulimits[0]["Hard"].as_i64.must_equal(2048_i64)
    ulimits[1]["Name"].as_s.must_equal("nproc")
    ulimits[1]["Soft"].as_i64.must_equal(512_i64)
    ulimits[1]["Hard"].as_i64.must_equal(512_i64)
    ulimits[2].as_h.must_be_empty
  end

  it "stringifies sysctls values and splits tmpfs only once" do
    result = PluginSpecHelper.run("docker_container", docker_parity_options_params({
      "sysctls" => %({"net.ipv4.ip_forward":1,"vm.x":true,"nested":[1,true]}),
      "tmpfs"   => %(["/run:mode=755,size=1m:extra","/anon",true]),
    }))
    host = parity_create_parameters(result)["HostConfig"]
    sysctls = host["Sysctls"]
    sysctls.as_h.keys.to_a.must_equal(["net.ipv4.ip_forward", "vm.x", "nested"])
    sysctls["net.ipv4.ip_forward"].as_s.must_equal("1")
    sysctls["vm.x"].as_s.must_equal("True")
    sysctls["nested"].as_s.must_equal("[1, True]")
    tmpfs = host["Tmpfs"]
    tmpfs.as_h.keys.to_a.must_equal(["/run", "/anon", "True"])
    tmpfs["/run"].as_s.must_equal("mode=755,size=1m:extra")
    tmpfs["/anon"].as_s.must_equal("")
    tmpfs["True"].as_s.must_equal("")
  end

  it "normalizes capabilities (cap_add), cap_drop and security_opts lists" do
    result = PluginSpecHelper.run("docker_container", docker_parity_options_params({
      "capabilities"  => %(["NET_ADMIN",true]),
      "cap_drop"      => %(["MKNOD",1]),
      "security_opts" => %([1,true,"label:disable"]),
    }))
    host = parity_create_parameters(result)["HostConfig"]
    host.as_h.keys.to_a.must_equal(["CapAdd", "CapDrop", "SecurityOpt"])
    host["CapAdd"].as_a.map(&.as_s).must_equal(["NET_ADMIN", "True"])
    host["CapDrop"].as_a.map(&.as_s).must_equal(["MKNOD", "1"])
    host["SecurityOpt"].as_a.map(&.as_s).must_equal(["1", "True", "label:disable"])
  end

  it "builds log config and restart policy payloads without optional halves" do
    result = PluginSpecHelper.run("docker_container", docker_parity_options_params({
      "log_driver"     => "syslog",
      "restart_policy" => "always",
    }))
    host = parity_create_parameters(result)["HostConfig"]
    host.as_h.keys.to_a.must_equal(["LogConfig", "RestartPolicy"])
    host["LogConfig"].as_h.keys.to_a.must_equal(["Type", "Config"])
    host["LogConfig"]["Type"].as_s.must_equal("syslog")
    host["LogConfig"]["Config"].as_h.must_be_empty
    restart = host["RestartPolicy"]
    restart.as_h.keys.to_a.must_equal(["Name", "MaximumRetryCount"])
    restart["Name"].as_s.must_equal("always")
    restart["MaximumRetryCount"].raw.must_be_nil
  end
end

describe "docker_container parity: option groups and recreate decisions" do
  it "recreates on healthcheck timing changes" do
    _result, params = parity_recreate({"healthcheck" => %({"test":["CMD","true"],"interval":"10s"})}, "healthcheck")
    params["Healthcheck"]["Interval"].as_i64.must_equal(10_000_000_000_i64)
  end

  it "recreates on device_requests changes" do
    _result, params = parity_recreate({"device_requests" => %([{"driver":"nvidia","capabilities":[["gpu"]]}])}, "device_requests")
    params["HostConfig"]["DeviceRequests"].as_a[0]["Driver"].as_s.must_equal("nvidia")
  end

  it "recreates on ulimits changes" do
    _result, params = parity_recreate({"ulimits" => %(["nofile:1024:2048"])}, "ulimits")
    params["HostConfig"]["Ulimits"].as_a[0]["Hard"].as_i64.must_equal(2048_i64)
  end

  it "recreates on sysctls changes" do
    _result, params = parity_recreate({"sysctls" => %({"vm.x":1})}, "sysctls")
    params["HostConfig"]["Sysctls"]["vm.x"].as_s.must_equal("1")
  end

  it "recreates on tmpfs changes" do
    _result, params = parity_recreate({"tmpfs" => %(["/run:rw"])}, "tmpfs")
    params["HostConfig"]["Tmpfs"]["/run"].as_s.must_equal("rw")
  end

  it "recreates on security_opts changes" do
    _result, params = parity_recreate({"security_opts" => %(["label:disable"])}, "security_opts")
    params["HostConfig"]["SecurityOpt"].as_a.map(&.as_s).must_equal(["label:disable"])
  end

  it "recreates on capabilities and cap_drop changes" do
    result, params = parity_recreate({"capabilities" => %(["NET_ADMIN"]), "cap_drop" => %(["MKNOD"])}, "capabilities")
    names = result["diff"]["differences"].as_a.map { |entry| entry.as_h.keys.first }
    names.must_equal(["capabilities", "cap_drop"])
    params["HostConfig"].as_h.keys.to_a.must_equal(["CapAdd", "CapDrop"])
  end

  it "recreates on log driver and log options changes" do
    result, params = parity_recreate({"log_driver" => "json-file", "log_options" => %({"max-size":"10m"})}, "log_driver")
    names = result["diff"]["differences"].as_a.map { |entry| entry.as_h.keys.first }
    names.must_equal(["log_driver", "log_options"])
    params["HostConfig"]["LogConfig"]["Config"]["max-size"].as_s.must_equal("10m")
  end

  it "keeps restart policy changes updatable without recreating" do
    result = PluginSpecHelper.run("docker_container", docker_parity_existing_params({
      "restart_policy"  => "always",
      "restart_retries" => "3",
    }))
    result["failed"].as_bool.must_equal(false)
    result["changed"].as_bool.must_equal(false)
    result["actions"].as_a.must_be_empty
    result["diff"].as_h.has_key?("differences").must_equal(false)
    result["diff"]["before"]["restart_policy"].as_s.must_equal("no")
    result["diff"]["after"]["restart_policy"].as_s.must_equal("always")
    result["diff"]["before"]["restart_retries"].as_i64.must_equal(0_i64)
    result["diff"]["after"]["restart_retries"].as_i64.must_equal(3_i64)
  end

  it "recreates with RestartPolicy in the create payload alongside other changes" do
    result, params = parity_recreate({"restart_policy" => "always", "restart_retries" => "5", "env" => %({"A":"2"})}, "env")
    names = result["diff"]["differences"].as_a.map { |entry| entry.as_h.keys.first }
    names.must_equal(["env", "restart_policy", "restart_retries"])
    host = params["HostConfig"]
    host.as_h.keys.to_a.must_equal(["RestartPolicy"])
    restart = host["RestartPolicy"]
    restart.as_h.keys.to_a.must_equal(["Name", "MaximumRetryCount"])
    restart["Name"].as_s.must_equal("always")
    restart["MaximumRetryCount"].as_i64.must_equal(5_i64)
  end
end

private DETACH_SUCCESS_INSPECT = <<-JSON
  {
    "Id": "dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd",
    "Image": "sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
    "Name": "/fb3208-wire",
    "State": {"Status": "created", "Running": false, "Paused": false},
    "Config": {
      "Hostname": "orig", "Domainname": "", "User": "", "AttachStdin": false,
      "AttachStdout": false, "AttachStderr": false, "Tty": true, "OpenStdin": false,
      "StdinOnce": false, "Env": ["PATH=/usr/bin"], "Cmd": ["sh", "-c", "echo hello"],
      "Image": "docker.io/library/alpine:latest", "Volumes": null, "WorkingDir": "",
      "Entrypoint": [], "Labels": {}
    },
    "HostConfig": {
      "NetworkMode": "bridge", "Binds": [], "PortBindings": {}, "Memory": 0,
      "LogConfig": {"Type": "json-file", "Config": null},
      "RestartPolicy": {"Name": "no", "MaximumRetryCount": 0}
    }
  }
  JSON

private def docker_parity_output_server(inspect_json : String, logs_body : String, status : Int32) : Socket::IPAddress
  running = [false]
  server = HTTP::Server.new do |context|
    response = context.response
    path = context.request.path
    response.headers["Content-Type"] = "application/json"
    case
    when path == "/version"
      response.print(DOCKER_PARITY_VERSION)
    when path == "/containers/json"
      response.print("[]")
    when path.matches?(%r{\A/images/.+/json\z})
      response.print(DOCKER_PARITY_IMAGE)
    when path == "/containers/create"
      running[0] = false
      response.print(%({"Id":"dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd"}))
    when path.matches?(%r{\A/containers/[^/]+/start\z})
      running[0] = true
      response.status_code = 204
    when path.matches?(%r{\A/containers/[^/]+/wait\z})
      response.print(%({"StatusCode":#{status}}))
    when path.matches?(%r{\A/containers/[^/]+/logs\z})
      response.print(logs_body)
    when path.matches?(%r{\A/containers/[^/]+/json\z})
      inspect_payload = JSON.parse(inspect_json)
      if running[0]
        state = inspect_payload["State"].as_h
        state["Status"] = JSON::Any.new("running")
        state["Running"] = JSON::Any.new(true)
      end
      response.print(inspect_payload.to_json)
    else
      response.status_code = 404
      response.print(%({"message":"spec: no route for #{path}"}))
    end
  end
  address = server.bind_unused_port
  spawn { server.listen }
  address
end

private def docker_parity_detach_params(address : Socket::IPAddress, extra : Hash(String, String) = {} of String => String) : Hash(String, String)
  {
    "name"        => "fb3208-wire",
    "image"       => "docker.io/library/alpine:latest",
    "command"     => "sh -c 'echo hello'",
    "pull"        => "never",
    "detach"      => "false",
    "debug"       => "true",
    "docker_host" => "tcp://127.0.0.1:#{address.port}",
  }.merge(extra)
end

describe "docker_container parity: detach=false success output" do
  it "captures output and exit status on a clean run" do
    address = docker_parity_output_server(DETACH_SUCCESS_INSPECT, "hello\n", 0)
    result = PluginSpecHelper.run("docker_container", docker_parity_detach_params(address))
    result["failed"].as_bool.must_equal(false)
    result["changed"].as_bool.must_equal(true)
    result["status"].as_i64.must_equal(0_i64)
    result["container"]["Output"].as_s.must_equal("hello\n")
    result["actions"].as_a.map { |action| action.as_h.keys.first }.must_equal(["created", "started"])
  end

  it "demultiplexes non-TTY logs and drops a body shorter than a frame header" do
    inspect = DETACH_SUCCESS_INSPECT.gsub(%("Tty": true), %("Tty": false))
    framed = docker_parity_output_server(inspect, "\x01\x00\x00\x00\x00\x00\x00\x06hello\n", 0)
    result = PluginSpecHelper.run("docker_container", docker_parity_detach_params(framed))
    result["failed"].as_bool.must_equal(false)
    result["container"]["Output"].as_s.must_equal("hello\n")
    short = docker_parity_output_server(inspect, "short\n", 0)
    short_result = PluginSpecHelper.run("docker_container", docker_parity_detach_params(short))
    short_result["failed"].as_bool.must_equal(false)
    short_result["container"]["Output"].as_s.must_equal("")
  end

  it "reports non-json-file log drivers without fetching logs" do
    inspect = DETACH_SUCCESS_INSPECT.gsub(%("Type": "json-file"), %("Type": "syslog"))
    address = docker_parity_output_server(inspect, "", 0)
    result = PluginSpecHelper.run("docker_container", docker_parity_detach_params(address))
    result["failed"].as_bool.must_equal(false)
    result["container"]["Output"].as_s.must_equal("Result logged using `syslog` driver")
  end
end
