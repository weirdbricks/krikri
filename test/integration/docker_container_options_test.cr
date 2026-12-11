require "../minitest_helper"

# Live parity for the docker_container options community.docker 5.2.1
# actually sends/compares (issue #2529), verified against
# ansible-playbook 2.21.6 + community.docker 5.2.1 on the podman
# docker-compatible socket: the full HostConfig/Config option surface
# lands on the created container, the updatable limits change in
# place (same container id), detach=false runs to completion with
# status/Output, paused pauses, and debug keeps the create action.
#
# A divergence-corpus case is not feasible here: the behaviour needs
# a live daemon, so (like the PostgreSQL live suites) this uses live
# specs gated on KRIKRI_DOCKER_TESTS plus the unit specs in
# test/unit/docker_container_options_test.cr. Expected values below
# are real's observed inspect/action shapes, never krikri's output.
DOCKER_OPTS_IMAGE = "docker.io/library/alpine:latest"

def docker_opts_params(name : String, extra : Hash(String, String) = {} of String => String) : Hash(String, String)
  {"name" => name, "image" => DOCKER_OPTS_IMAGE, "command" => "sleep 60",
   "pull" => "False", "docker_host" => "unix:///run/user/1000/podman/podman.sock"}.merge(extra)
end

def docker_opts_cleanup(name : String) : Nil
  PluginSpecHelper.run("docker_container",
    {"name" => name, "state" => "absent", "docker_host" => "unix:///run/user/1000/podman/podman.sock"})
end

describe "docker_container extended options" do
  serial!

  it "lands hostname/user/working_dir/tty/interactive/read_only on the container", tags: :docker do
    skip_unless_live_docker
    name = "krikri-spec___2529-cfg-#{Process.pid}"
    begin
      result = PluginSpecHelper.run("docker_container", docker_opts_params(name, {
        "state" => "present", "hostname" => "myhost", "user" => "1000:1000",
        "working_dir" => "/tmp", "tty" => "true", "interactive" => "true",
        "read_only" => "true", "init" => "true", "stop_signal" => "SIGUSR1",
        "stop_timeout" => "7", "capabilities" => "SYS_ADMIN",
        "dns_servers" => "1.1.1.1", "etc_hosts" => %({"myhost.example":"1.2.3.4"}),
        "exposed_ports" => "1234",
      }))
      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true, result.to_json)
      config = result["container"]["Config"].as_h
      config["Hostname"].as_s.must_equal("myhost")
      config["User"].as_s.must_equal("1000:1000")
      config["WorkingDir"].as_s.must_equal("/tmp")
      config["Tty"].as_bool.must_equal(true)
      config["OpenStdin"].as_bool.must_equal(true)
      config["StopSignal"].as_s.must_equal("10")
      config["StopTimeout"].as_i64.must_equal(7)
      config["ExposedPorts"].as_h.has_key?("1234/tcp").must_equal(true)
      host_config = result["container"]["HostConfig"].as_h
      host_config["ReadonlyRootfs"].as_bool.must_equal(true)
      host_config["Init"].as_bool.must_equal(true)
      host_config["CapAdd"].as_a.map(&.as_s).must_equal(["SYS_ADMIN"])
      host_config["Dns"].as_a.map(&.as_s).must_equal(["1.1.1.1"])
      host_config["ExtraHosts"].as_a.map(&.as_s).must_equal(["myhost.example:1.2.3.4"])
    ensure
      docker_opts_cleanup(name)
    end
  end

  it "updates resource limits in place instead of recreating", tags: :docker do
    skip_unless_live_docker
    name = "krikri-spec___2529-limits-#{Process.pid}"
    begin
      first = PluginSpecHelper.run("docker_container", docker_opts_params(name, {"memory" => "100M"}))
      first["changed"].as_bool.must_equal(true)
      second = PluginSpecHelper.run("docker_container", docker_opts_params(name, {"memory" => "200M", "debug" => "true"}))
      falsey?(second["failed"]?.try(&.as_bool)).must_equal(true, second.to_json)
      second["changed"].as_bool.must_equal(true)
      second["container"]["Id"].as_s.must_equal(first["container"]["Id"].as_s)
      second["container"]["HostConfig"]["Memory"].as_i64.must_equal(209715200)
      second["actions"].as_a.any? { |a| a.as_h.has_key?("updated") }.must_equal(true)
    ensure
      docker_opts_cleanup(name)
    end
  end

  it "runs detach=false to completion with status and Output", tags: :docker do
    skip_unless_live_docker
    name = "krikri-spec___2529-detach-#{Process.pid}"
    begin
      result = PluginSpecHelper.run("docker_container", docker_opts_params(name, {
        "command" => "echo hello2529", "detach" => "false",
      }))
      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true, result.to_json)
      result["status"].as_i64.must_equal(0)
      result["container"]["Output"].as_s.must_equal("hello2529\n")
    ensure
      docker_opts_cleanup(name)
    end
  end

  it "pauses and unpauses with paused:", tags: :docker do
    skip_unless_live_docker
    name = "krikri-spec___2529-paused-#{Process.pid}"
    begin
      first = PluginSpecHelper.run("docker_container", docker_opts_params(name, {"paused" => "true"}))
      first["container"]["State"]["Paused"].as_bool.must_equal(true)
      again = PluginSpecHelper.run("docker_container", docker_opts_params(name, {"paused" => "true"}))
      again["changed"].as_bool.must_equal(false)
      third = PluginSpecHelper.run("docker_container", docker_opts_params(name, {"paused" => "false"}))
      third["changed"].as_bool.must_equal(true)
      third["container"]["State"]["Paused"].as_bool.must_equal(false)
    ensure
      docker_opts_cleanup(name)
    end
  end

  it "keeps the created action in debug mode with real's create_parameters", tags: :docker do
    skip_unless_live_docker
    name = "krikri-spec___2529-debug-#{Process.pid}"
    begin
      result = PluginSpecHelper.run("docker_container", docker_opts_params(name, {
        "debug" => "true", "hostname" => "myhost", "capabilities" => "SYS_ADMIN",
        "memory" => "100M", "volumes" => "/tmp:/data:ro",
      }))
      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true, result.to_json)
      actions = result["actions"].as_a
      created = actions.find { |a| a.as_h.has_key?("created") }
      created.nil?.must_equal(false)
      params = created.not_nil!["create_parameters"].as_h
      params["Hostname"].as_s.must_equal("myhost")
      params["AttachStdout"].as_bool.must_equal(true)
      params["HostConfig"]["CapAdd"].as_a.map(&.as_s).must_equal(["SYS_ADMIN"])
      params["HostConfig"]["Memory"].as_i64.must_equal(104857600)
      params["HostConfig"]["Binds"].as_a.map(&.as_s).must_equal(["/tmp:/data:ro"])
      actions.any? { |a| a.as_h.has_key?("started") }.must_equal(true)
    ensure
      docker_opts_cleanup(name)
    end
  end

  it "rejects an invalid volumes mode with real's wording", tags: :docker do
    skip_unless_live_docker
    name = "krikri-spec___2529-volmode-#{Process.pid}"
    begin
      result = PluginSpecHelper.run("docker_container", docker_opts_params(name, {
        "state" => "present", "volumes" => "/tmp:/data:bogusmode",
      }))
      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("Found invalid volumes mode: bogusmode")
    ensure
      docker_opts_cleanup(name)
    end
  end
end
