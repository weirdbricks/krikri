require "../minitest_helper"
require "http/server"

# docker_container decides "already started"/"already stopped" from the inspect
# payload's State.Running, exactly like real's is_container_running
# (community.docker's _module_container/docker_api.py). Docker keeps Running
# true while a crash-looping container waits out its restart policy's backoff
# and lists that container with State "restarting", so comparing the
# container-list spelling against "running" reported changed in check mode
# where real reports ok (issue #2184: collivier.xtesting's Jenkins, whose
# image ships a CasC config without the matrix-auth plugin and therefore
# crash-loops on every host under `restart_policy: always`).
#
# The fake daemon below answers with Docker's own pair for such a container -
# State "restarting" in the list, State.Running true in inspect - so both
# verdicts are pinned without a Docker daemon (podman has no restarting state).
private DOCKER_RESTART_INSPECT = <<-JSON
  {
    "Id": "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
    "Created": "2026-01-12T09:59:59.000000000Z",
    "Path": "jenkins.sh",
    "Args": [],
    "State": {
      "Status": "restarting",
      "Running": true,
      "Paused": false,
      "Restarting": true,
      "OOMKilled": false,
      "Dead": false,
      "Pid": 0,
      "ExitCode": 1,
      "Error": "",
      "StartedAt": "2026-01-12T10:00:00.000000000Z",
      "FinishedAt": "2026-01-12T10:00:01.000000000Z"
    },
    "Image": "sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
    "Name": "/jenkins",
    "RestartCount": 12,
    "Driver": "overlay2",
    "Mounts": [],
    "HostConfig": {
      "NetworkMode": "bridge",
      "RestartPolicy": {"Name": "always", "MaximumRetryCount": 0}
    },
    "Config": {
      "Hostname": "jenkins",
      "Env": [
        "PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin",
        "JENKINS_OPTS=--prefix=/"
      ],
      "Cmd": null,
      "Image": "opnfv/xtesting-jenkins:lts-slim",
      "Volumes": null,
      "WorkingDir": "",
      "Entrypoint": null,
      "Labels": {},
      "ExposedPorts": null
    },
    "NetworkSettings": {
      "Networks": {
        "bridge": {
          "NetworkID": "cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc",
          "EndpointID": "",
          "Gateway": "172.17.0.1",
          "IPAddress": "172.17.0.2",
          "IPPrefixLen": 16,
          "MacAddress": "02:42:ac:11:00:02"
        }
      }
    }
  }
  JSON

private DOCKER_RESTART_LIST = <<-JSON
  [
    {
      "Id": "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
      "Names": ["/jenkins"],
      "Image": "opnfv/xtesting-jenkins:lts-slim",
      "ImageID": "sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
      "Command": "jenkins.sh",
      "Created": 1768211999,
      "Ports": [],
      "Labels": {},
      "State": "restarting",
      "Status": "Restarting (1) 5 seconds ago",
      "HostConfig": {"NetworkMode": "bridge"},
      "NetworkSettings": {"Networks": {"bridge": {}}},
      "Mounts": []
    }
  ]
  JSON

private DOCKER_RESTART_IMAGE = <<-JSON
  {
    "Id": "sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
    "RepoTags": ["opnfv/xtesting-jenkins:lts-slim"],
    "RepoDigests": [],
    "Created": "2026-01-01T00:00:00.000000000Z",
    "Architecture": "amd64",
    "Os": "linux",
    "Config": {
      "Env": ["PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"],
      "Cmd": null,
      "Image": "opnfv/xtesting-jenkins:lts-slim",
      "WorkingDir": "",
      "Entrypoint": null,
      "Labels": {},
      "ExposedPorts": null
    }
  }
  JSON

private DOCKER_RESTART_VERSION = %({"ApiVersion":"1.41","MinAPIVersion":"1.12","Version":"24.0.9","Os":"linux","Arch":"amd64"})

private DOCKER_RESTART_SERVER = HTTP::Server.new do |context|
  response = context.response
  response.headers["Content-Type"] = "application/json"
  # The SDK's version negotiation may prefix every path (/v1.41/...).
  path = context.request.path.sub(/\A\/v\d+(?:\.\d+)?/, "")
  case
  when path.ends_with?("/_ping")
    response.headers["API-Version"] = "1.41"
    response.print("OK")
  when path == "/version"
    response.print(DOCKER_RESTART_VERSION)
  when path == "/containers/json"
    response.print(DOCKER_RESTART_LIST)
  when path.matches?(%r{\A/containers/[^/]+/json\z})
    response.print(DOCKER_RESTART_INSPECT)
  when path.matches?(%r{\A/containers/[^/]+/start\z})
    # Docker's answer for a container that is already started, which is what
    # a restarting one is.
    response.status_code = 304
  when path.matches?(%r{\A/images/[^/]+(?:/[^/]+)*/json\z})
    response.print(DOCKER_RESTART_IMAGE)
  else
    response.status_code = 404
    response.print(%({"message":"spec: no route for #{path}"}))
  end
end

private DOCKER_RESTART_ADDRESS = DOCKER_RESTART_SERVER.bind_unused_port
spawn { DOCKER_RESTART_SERVER.listen }

describe "docker_container restarting container" do
  private def restarting_params(state : String) : Hash(String, String)
    {
      "name"                => "jenkins",
      "image"               => "opnfv/xtesting-jenkins:lts-slim",
      "state"               => state,
      "restart_policy"      => "always",
      "recreate"            => "false",
      "docker_host"         => "tcp://127.0.0.1:#{DOCKER_RESTART_ADDRESS.port}",
      "_ansible_check_mode" => "true",
    }
  end

  it "reports a restarting container as already started in check mode" do
    result = PluginSpecHelper.run("docker_container", restarting_params("started"))

    result["failed"].as_bool.must_equal(false)
    result["changed"].as_bool.must_equal(false)
  end

  it "reports stopping a restarting container as a change in check mode" do
    result = PluginSpecHelper.run("docker_container", restarting_params("stopped"))

    result["failed"].as_bool.must_equal(false)
    result["changed"].as_bool.must_equal(true)
  end
end
