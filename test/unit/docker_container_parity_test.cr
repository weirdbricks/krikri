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

private DOCKER_PARITY_EXISTING_SERVER = HTTP::Server.new do |context|
  response = context.response
  response.headers["Content-Type"] = "application/json"
  path = context.request.path
  case
  when path == "/version"
    response.print(DOCKER_PARITY_VERSION)
  when path == "/containers/json"
    response.print(DOCKER_PARITY_LIST)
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
