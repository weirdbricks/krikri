require "../minitest_helper"
require "http/server"

# docker_container's daemon-call failures (issue #3440). The plugin used to
# swallow them in bare rescues, so a failed /info, a malformed /info body or a
# failed logs request came out as a plausible default. Each case below runs the
# real plugin against a fake daemon on a unix socket in the test's scratch
# directory; no Docker daemon is involved.
#
# What real community.docker 5.2.1 does for these (the installed copy read
# for this pin: ansible_collections/community/docker under ~/.ansible):
# - /version is fetched by AnsibleDockerClientBase's constructor; a failure is
#   "Error connecting: ..." and the module fails there.
# - info() (get_host_info) raises the SDK's APIError for an error status, which
#   run() reports as "An unexpected Docker error occurred: ...".
# - info() decodes with response.json(); a body that is not JSON raises
#   requests' JSONDecodeError, a RequestException, which run() reports as
#   "An unexpected requests error occurred when trying to talk to the Docker
#   daemon: ...".
# - get_container_output() does not catch a failed logs request, so it fails
#   the module the same way as any other APIError.

private DDF_ID = "c0ffee00000000000000000000000000000000000000000000000000000000ee"

private DDF_VERSION = %({"ApiVersion":"1.43","MinAPIVersion":"1.12","Version":"27.0.0","Os":"linux","Arch":"amd64"})

private DDF_IMAGE = <<-JSON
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

private DDF_CONTAINER = <<-JSON
  {
    "Id": "#{DDF_ID}",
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

private DDF_LIST = <<-JSON
  [
    {
      "Id": "#{DDF_ID}",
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

# A fake daemon for one test: routes are (method, path pattern, status, body),
# first match wins, and the version prefix (/v1.43/...) is stripped before
# matching. A request with no route gets a 404 that names it, so a missing
# route shows up in the module's output instead of hanging the test.
private class DdfDaemon
  alias Route = {String, Regex, Int32, String}

  def self.serve(routes : Array(Route), &) : Nil
    socket = PluginSpecHelper.tmp_path("ddf.sock")
    server = HTTP::Server.new do |context|
      context.response.headers["Content-Type"] = "application/json"
      method = context.request.method
      path = context.request.path.sub(%r{\A/v\d+(?:\.\d+)?}, "")
      route = routes.find { |entry| entry[0] == method && entry[1].matches?(path) }
      if route
        context.response.status_code = route[2]
        context.response.print(route[3])
      else
        context.response.status_code = 404
        context.response.print(%({"message":"ddf: no route for #{method} #{path}"}))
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

describe "docker_container daemon call failures" do
  private def ddf_params(host : String, extra : Hash(String, String) = {} of String => String) : Hash(String, String)
    {
      "name"        => "ddf-web",
      "image"       => "busybox",
      "state"       => "started",
      "pull"        => "never",
      "docker_host" => host,
    }.merge(extra)
  end

  private def ddf_base_routes : Array(DdfDaemon::Route)
    [
      {"GET", %r{\A/version\z}, 200, DDF_VERSION},
      {"GET", %r{\A/images/[^/]+/json\z}, 200, DDF_IMAGE},
      {"GET", %r{\A/containers/json\z}, 200, "[]"},
      {"GET", %r{\A/containers/ddf-web/json\z}, 404, %({"message":"No such container: ddf-web"})},
    ]
  end

  it "fails the module when the version probe fails instead of assuming API 1.41" do
    routes = [{"GET", %r{\A/version\z}, 500, %({"message":"version broke"})}] of DdfDaemon::Route
    DdfDaemon.serve(routes) do |host|
      result = PluginSpecHelper.run("docker_container", ddf_params(host))

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal(%(Error connecting: Error while fetching server API version: 500 Server Error for http+docker://localhost/version: Internal Server Error ("version broke")))
    end
  end

  # /info is read while an existing container is compared with the request
  # (the daemon client is only handed to the comparison from there on), so
  # these cases run against a container that already exists.
  private def ddf_existing_routes : Array(DdfDaemon::Route)
    [
      {"GET", %r{\A/version\z}, 200, DDF_VERSION},
      {"GET", %r{\A/images/[^/]+/json\z}, 200, DDF_IMAGE},
      {"GET", %r{\A/containers/json\z}, 200, DDF_LIST},
      {"GET", %r{\A/containers/#{DDF_ID}/json\z}, 200, DDF_CONTAINER},
    ]
  end

  it "fails the module when /info answers an error status" do
    routes = ddf_existing_routes + [{"GET", %r{\A/info\z}, 500, %({"message":"info broke"})}]
    DdfDaemon.serve(routes) do |host|
      result = PluginSpecHelper.run("docker_container", ddf_params(host, {"platform" => "linux"}))

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal(%(An unexpected Docker error occurred: 500 Server Error for http+docker://localhost/v1.43/info: Internal Server Error ("info broke")))
    end
  end

  it "fails the module when /info returns a body that is not JSON" do
    routes = ddf_existing_routes + [{"GET", %r{\A/info\z}, 200, "not json"}]
    DdfDaemon.serve(routes) do |host|
      result = PluginSpecHelper.run("docker_container", ddf_params(host, {"platform" => "linux"}))

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("An unexpected requests error occurred when trying to talk to the Docker daemon: Expecting value: line 1 column 1 (char 0)")
    end
  end

  it "fails the module when the logs request fails instead of reporting empty output" do
    routes = ddf_base_routes + [
      {"POST", %r{\A/containers/create\z}, 201, %({"Id":"#{DDF_ID}","Warnings":[]})},
      {"POST", %r{\A/containers/#{DDF_ID}/start\z}, 204, ""},
      {"POST", %r{\A/containers/#{DDF_ID}/wait\z}, 200, %({"StatusCode":0})},
      {"GET", %r{\A/containers/#{DDF_ID}/json\z}, 200, DDF_CONTAINER},
      {"GET", %r{\A/containers/#{DDF_ID}/logs\z}, 500, %({"message":"logs broke"})},
    ] of DdfDaemon::Route
    DdfDaemon.serve(routes) do |host|
      result = PluginSpecHelper.run("docker_container", ddf_params(host, {"detach" => "false"}))

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal(%(An unexpected Docker error occurred: 500 Server Error for http+docker://localhost/v1.43/containers/#{DDF_ID}/logs?stderr=1&stdout=1&timestamps=0&follow=0&tail=all: Internal Server Error ("logs broke")))
    end
  end

  it "reports the logs output when the logs request succeeds" do
    # One stdout frame: stream type 1, four padding bytes, big-endian length 5.
    frame = String.new(Bytes[1, 0, 0, 0, 0, 0, 0, 5]) + "hello"
    routes = ddf_base_routes + [
      {"POST", %r{\A/containers/create\z}, 201, %({"Id":"#{DDF_ID}","Warnings":[]})},
      {"POST", %r{\A/containers/#{DDF_ID}/start\z}, 204, ""},
      {"POST", %r{\A/containers/#{DDF_ID}/wait\z}, 200, %({"StatusCode":0})},
      {"GET", %r{\A/containers/#{DDF_ID}/json\z}, 200, DDF_CONTAINER},
      {"GET", %r{\A/containers/#{DDF_ID}/logs\z}, 200, frame},
    ] of DdfDaemon::Route
    DdfDaemon.serve(routes) do |host|
      result = PluginSpecHelper.run("docker_container", ddf_params(host, {"detach" => "false"}))

      result["failed"].as_bool.must_equal(false)
      result["container"]["Output"].as_s.must_equal("hello")
    end
  end
end

describe "docker_container tmpfs_options element conversion" do
  # Argument validation runs before any daemon is contacted, so an unreachable
  # docker_host is enough to show the wording.
  private def tmpfs_params(element : String) : Hash(String, String)
    {
      "name"        => "ddf-tmpfs",
      "image"       => "busybox",
      "state"       => "present",
      "docker_host" => "unix:///nonexistent-ddf.sock",
      "mounts"      => %([{"target": "/data", "source": "", "type": "tmpfs", "tmpfs_options": [#{element.to_json}]}]),
    }
  end

  it "reports a braced element that does not evaluate as check_type_dict does" do
    result = PluginSpecHelper.run("docker_container", tmpfs_params("{not a dict"))

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Elements value for option 'tmpfs_options' found in 'mounts' is of type str and we were unable to convert to dict: unable to evaluate string as dictionary")
  end

  it "keeps the key=value wording for an element that is neither braced nor key=value" do
    result = PluginSpecHelper.run("docker_container", tmpfs_params("plain words"))

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Elements value for option 'tmpfs_options' found in 'mounts' is of type str and we were unable to convert to dict: dictionary requested, could not parse JSON or key=value")
  end
end
