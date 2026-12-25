require "../minitest_helper"
require "http/server"

# docker_container's container:<name> targets for ipc_mode, network_mode and
# pid_mode (issue #3441), and the platform comparison that reads the daemon's
# architecture (issue #3441, part 3).
#
# What real community.docker 5.2.1 does (read from docker_api.py and module.py,
# and checked against a fake daemon with ansible-core 2.21.6):
# - _collect_params runs _preprocess_container_names once for each option that
#   names a target, at collect time. Each run is a container list
#   (GET /containers/json) and, when the list has the target, an inspect by ID.
#   The lookup is not memoized, so three options naming one target make three
#   lookups.
# - A miss keeps the value verbatim and calls module.warn(). The module's warning
#   store and Display both drop an identical message, so one target gives one
#   warning in the result however many options name it. Warnings for different
#   targets keep the order of the options (ipc_mode, network_mode, pid_mode).
# - absent() never collects the parameters, so an absent run resolves nothing
#   and warns about nothing.
# - The create request carries platform=<the parameter as given>; real's
#   daemon-based normalization only feeds the comparison.

private DCN_ID = "c0ffee00000000000000000000000000000000000000000000000000000000ee"

private DCN_VERSION = %({"ApiVersion":"1.43","MinAPIVersion":"1.12","Version":"27.0.0","Os":"linux","Arch":"amd64"})

private DCN_INFO = %({"OSType":"linux","Architecture":"x86_64","ServerVersion":"27.0.0"})

private DCN_IMAGE = <<-JSON
  {
    "Id": "sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
    "RepoTags": ["busybox:latest"],
    "RepoDigests": [],
    "Created": "2026-01-01T00:00:00.000000000Z",
    "Architecture": "amd64",
    "Os": "linux",
    "Config": {
      "Env": ["PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"],
      "Cmd": ["sh"],
      "Image": "busybox",
      "WorkingDir": "",
      "Entrypoint": null,
      "Labels": {},
      "ExposedPorts": null
    }
  }
  JSON

private DCN_IMAGES = <<-JSON
  [
    {
      "Id": "sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
      "ParentId": "",
      "RepoTags": ["busybox:latest"],
      "RepoDigests": [],
      "Created": 1767225600,
      "Size": 1,
      "SharedSize": -1,
      "Containers": -1,
      "Labels": {}
    }
  ]
  JSON

private DCN_CONTAINER = <<-JSON
  {
    "Id": "#{DCN_ID}",
    "Created": "2026-01-01T00:00:01.000000000Z",
    "Path": "sh",
    "Args": [],
    "State": {
      "Status": "exited",
      "Running": false,
      "Paused": false,
      "Restarting": false,
      "OOMKilled": false,
      "Dead": false,
      "Pid": 0,
      "ExitCode": 0,
      "Error": "",
      "StartedAt": "2026-01-01T00:00:02.000000000Z",
      "FinishedAt": "2026-01-01T00:00:03.000000000Z"
    },
    "Image": "sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
    "Name": "/ddf-web",
    "RestartCount": 0,
    "Driver": "overlay2",
    "Mounts": [],
    "HostConfig": {
      "NetworkMode": "default",
      "LogConfig": {"Type": "json-file", "Config": {}},
      "RestartPolicy": {"Name": "no", "MaximumRetryCount": 0}
    },
    "Config": {
      "Hostname": "ddf-web",
      "Env": [],
      "Cmd": ["sh"],
      "Image": "busybox",
      "Volumes": null,
      "WorkingDir": "",
      "Entrypoint": null,
      "Labels": {},
      "ExposedPorts": null,
      "Tty": false
    },
    "NetworkSettings": {"Networks": {}}
  }
  JSON

private DCN_LIST = <<-JSON
  [
    {
      "Id": "#{DCN_ID}",
      "Names": ["/ddf-web"],
      "Image": "busybox",
      "ImageID": "sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
      "Command": "sh",
      "Created": 1767225601,
      "Ports": [],
      "Labels": {},
      "State": "exited",
      "Status": "Exited (0) 1 second ago",
      "HostConfig": {"NetworkMode": "default"},
      "NetworkSettings": {"Networks": {}},
      "Mounts": []
    }
  ]
  JSON

# A fake daemon that also records every request as "METHOD /path" (the version
# prefix and the query string removed), so a test can count the lookups.
# Routes are (method, path pattern, status, body); the first match wins, and a
# request with no route gets a 404 that names it.
private class DcnDaemon
  alias Route = {String, Regex, Int32, String}

  def self.serve(routes : Array(Route), requests : Array(String), &) : Nil
    socket = PluginSpecHelper.tmp_path("dcn.sock")
    server = HTTP::Server.new do |context|
      context.response.headers["Content-Type"] = "application/json"
      method = context.request.method
      path = context.request.path.sub(%r{\A/v\d+(?:\.\d+)?}, "")
      requests << "#{method} #{path}"
      route = routes.find { |entry| entry[0] == method && entry[1].matches?(path) }
      if route
        context.response.status_code = route[2]
        context.response.print(route[3])
      else
        context.response.status_code = 404
        context.response.print(%({"message":"dcn: no route for #{method} #{path}"}))
      end
    end
    server.bind_unix(socket)
    spawn { server.listen }
    begin
      yield "unix://#{socket}"
    ensure
      server.close
    end
  end
end

describe "docker_container container:<name> targets" do
  # ddf-web exists on the fake daemon; the module's own container, ddf-new, does
  # not, so the module's main lookup is a list and never an inspect.
  private def dcn_routes : Array(DcnDaemon::Route)
    [
      {"GET", %r{\A/version\z}, 200, DCN_VERSION},
      {"GET", %r{\A/info\z}, 200, DCN_INFO},
      {"GET", %r{\A/containers/json\z}, 200, DCN_LIST},
      {"GET", %r{\A/containers/#{DCN_ID}/json\z}, 200, DCN_CONTAINER},
      {"GET", %r{\A/images/json\z}, 200, DCN_IMAGES},
      {"GET", %r{\A/images/[^/]+/json\z}, 200, DCN_IMAGE},
    ] of DcnDaemon::Route
  end

  private def dcn_params(host : String, extra : Hash(String, String)) : Hash(String, String)
    {
      "name"                => "ddf-new",
      "image"               => "busybox",
      "state"               => "started",
      "pull"                => "never",
      "_ansible_check_mode" => "true",
      "_ansible_diff"       => "true",
      "docker_host"         => host,
    }.merge(extra)
  end

  # Runs the plugin once against the fake daemon and returns its result with the
  # requests the daemon saw, in order.
  private def dcn_run(extra : Hash(String, String)) : {JSON::Any, Array(String)}
    requests = [] of String
    result = JSON.parse("{}")
    DcnDaemon.serve(dcn_routes, requests) do |host|
      result = PluginSpecHelper.run("docker_container", dcn_params(host, extra))
    end
    {result, requests}
  end

  private def dcn_warning(target : String) : String
    %(Cannot find a container with name or ID "#{target}")
  end

  it "looks an existing target up once for one option" do
    result, requests = dcn_run({"ipc_mode" => "container:ddf-web"})

    result["failed"].as_bool.must_equal(false)
    # One lookup for the target and one for the module's own container, ddf-new.
    requests.count("GET /containers/json").must_equal(2)
    requests.count("GET /containers/#{DCN_ID}/json").must_equal(1)
    result["warnings"]?.must_be_nil
    params = result["actions"].as_a[0]["create_parameters"]
    params["HostConfig"]["IpcMode"].as_s.must_equal("container:#{DCN_ID}")
  end

  it "looks an existing target up once per option that names it" do
    result, requests = dcn_run({
      "ipc_mode"     => "container:ddf-web",
      "network_mode" => "container:ddf-web",
      "pid_mode"     => "container:ddf-web",
    })

    result["failed"].as_bool.must_equal(false)
    # Three option lookups, each a list and an inspect by ID, then the module's own list.
    requests.count("GET /containers/json").must_equal(4)
    requests.count("GET /containers/#{DCN_ID}/json").must_equal(3)
    result["warnings"]?.must_be_nil
    host_config = result["actions"].as_a[0]["create_parameters"]["HostConfig"]
    host_config["IpcMode"].as_s.must_equal("container:#{DCN_ID}")
    host_config["NetworkMode"].as_s.must_equal("container:#{DCN_ID}")
    host_config["PidMode"].as_s.must_equal("container:#{DCN_ID}")
  end

  it "keeps a missing target verbatim and warns once for three options naming it" do
    result, requests = dcn_run({
      "ipc_mode"     => "container:nosuch",
      "network_mode" => "container:nosuch",
      "pid_mode"     => "container:nosuch",
    })

    result["failed"].as_bool.must_equal(false)
    result["warnings"].as_a.map(&.as_s).must_equal([dcn_warning("nosuch")])
    # Each option still looks the target up in the list; there is nothing to inspect.
    requests.count("GET /containers/json").must_equal(4)
    requests.count { |line| line.starts_with?("GET /containers/nosuch") }.must_equal(0)
    host_config = result["actions"].as_a[0]["create_parameters"]["HostConfig"]
    host_config["IpcMode"].as_s.must_equal("container:nosuch")
    host_config["NetworkMode"].as_s.must_equal("container:nosuch")
    host_config["PidMode"].as_s.must_equal("container:nosuch")
  end

  it "warns once per missing target, in option order" do
    result, _ = dcn_run({
      "pid_mode"     => "container:nosuch2",
      "network_mode" => "container:nosuch1",
      "ipc_mode"     => "container:nosuch1",
    })

    result["failed"].as_bool.must_equal(false)
    result["warnings"].as_a.map(&.as_s).must_equal([dcn_warning("nosuch1"), dcn_warning("nosuch2")])
    host_config = result["actions"].as_a[0]["create_parameters"]["HostConfig"]
    host_config["IpcMode"].as_s.must_equal("container:nosuch1")
    host_config["PidMode"].as_s.must_equal("container:nosuch2")
  end

  it "resolves no container name for absent and warns about none" do
    result, requests = dcn_run({
      "state"    => "absent",
      "ipc_mode" => "container:nosuch",
    })

    result["failed"].as_bool.must_equal(false)
    result["warnings"]?.must_be_nil
    # Only the module's own lookup of ddf-new, which is missing.
    requests.count { |line| line.starts_with?("GET /containers/") }.must_equal(1)
  end

  it "compares an existing container against the resolved target id" do
    result, _ = dcn_run({
      "name"     => "ddf-web",
      "ipc_mode" => "container:ddf-web",
    })

    result["failed"].as_bool.must_equal(false)
    result["changed"].as_bool.must_equal(true)
    difference = result["diff"]["differences"].as_a.find! { |entry| entry.as_h.has_key?("ipc_mode") }
    difference["ipc_mode"]["parameter"].as_s.must_equal("container:#{DCN_ID}")
    difference["ipc_mode"]["container"].raw.must_be_nil
  end
end

describe "docker_container platform comparison" do
  it "treats an architecture-only platform as matching the daemon's OS" do
    routes = [
      {"GET", %r{\A/version\z}, 200, DCN_VERSION},
      {"GET", %r{\A/info\z}, 200, DCN_INFO},
      {"GET", %r{\A/containers/json\z}, 200, DCN_LIST},
      {"GET", %r{\A/containers/#{DCN_ID}/json\z}, 200, DCN_CONTAINER},
      {"GET", %r{\A/images/[^/]+/json\z}, 200, DCN_IMAGE},
    ] of DcnDaemon::Route
    requests = [] of String
    result = JSON.parse("{}")
    DcnDaemon.serve(routes, requests) do |host|
      result = PluginSpecHelper.run("docker_container", {
        "name"                => "ddf-web",
        "image"               => "busybox",
        "state"               => "started",
        "pull"                => "never",
        "platform"            => "amd64",
        "_ansible_check_mode" => "true",
        "_ansible_diff"       => "true",
        "docker_host"         => host,
      })
    end

    # Real expands "amd64" with the daemon's OS (linux/amd64), which equals the
    # image's own platform, so the platform is not a difference.
    result["failed"].as_bool.must_equal(false)
    # No differences at all leaves the key out, so an absent list counts as none.
    differences = result["diff"]?.try(&.["differences"]?).try(&.as_a?) || [] of JSON::Any
    differences.none? { |entry| entry.as_h.has_key?("platform") }.must_equal(true)
  end
end
