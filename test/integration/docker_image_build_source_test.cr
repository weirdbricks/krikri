require "../minitest_helper"
require "../../src/krikri/plugin_helpers/docker_build_api"

# docker_image's source: build (issue #2527).
#
# Real's AnsibleDockerClient is constructed - and its first daemon round
# trip, GET /version, made - before the module body ever looks at
# `source:`, so an unreachable daemon is the failure every source reports.
# krikri used to reject source: build from its own params instead, without
# touching the daemon (the round's check-mode diff: ansible's
# "Error connecting: ..." vs krikri's "only source: pull ...").
DOCKER_BUILD_SOURCE_REFUSED_SOCKET = "unix:///nonexistent-krikri-issue-2527/docker.sock"

# The podman `system service` endpoint the other docker specs use; the
# daemon-dependent cases below skip when it is not up.
DOCKER_BUILD_SOURCE_SOCKET      = "unix:///run/user/1000/podman/podman.sock"
DOCKER_BUILD_SOURCE_SOCKET_PATH = "/run/user/1000/podman/podman.sock"

def docker_build_source_socket? : Bool
  File.exists?(DOCKER_BUILD_SOURCE_SOCKET_PATH)
end

# Per-process, so no image a previous run built can short-circuit the
# build path these specs exercise (real reports changed: false for an
# existing image without force_source).
def docker_build_source_name : String
  "krikri-spec-issue2527-build-#{Process.pid}"
end

def docker_build_source_params(name : String, path : String, extra : Hash(String, String) = {} of String => String) : Hash(String, String)
  {"name" => name, "tag" => "1", "source" => "build",
   "build" => %({"path":"#{path}"})}.merge(extra)
end

describe "docker_image source: build" do
  serial!

  it "reports the daemon connection failure before any build handling" do
    result = PluginSpecHelper.run("docker_image",
      docker_build_source_params(docker_build_source_name, "/tmp/krikri-issue-2527-ctx",
        {"docker_host" => DOCKER_BUILD_SOURCE_REFUSED_SOCKET, "_ansible_check_mode" => "true"}))
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal(
      "Error connecting: Error while fetching server API version: " \
      "('Connection aborted.', FileNotFoundError(2, 'No such file or directory'))")
  end

  it "records the build it would run in check mode" do
    skip("no Docker-API socket at #{DOCKER_BUILD_SOURCE_SOCKET_PATH}") unless docker_build_source_socket?
    path = PluginSpecHelper.tmp_path("build-context")
    Dir.mkdir_p(path)
    File.write(File.join(path, "Dockerfile"), "FROM scratch\n")

    result = PluginSpecHelper.run("docker_image",
      docker_build_source_params(docker_build_source_name, path,
        {"docker_host" => DOCKER_BUILD_SOURCE_SOCKET, "_ansible_check_mode" => "true"}))
    result.as_h.keys.to_a.must_equal(["changed", "actions", "image", "failed"])
    result["changed"].as_bool.must_equal(true)
    result["actions"].as_a.map(&.as_s).must_equal(
      ["Built image #{docker_build_source_name}:1 from #{path}"])
    result["image"].as_h.empty?.must_equal(true)
  end

  it "fails a missing build path the way real's os.path.isdir check does" do
    skip("no Docker-API socket at #{DOCKER_BUILD_SOURCE_SOCKET_PATH}") unless docker_build_source_socket?
    path = PluginSpecHelper.tmp_path("absent-build-context")

    result = PluginSpecHelper.run("docker_image",
      docker_build_source_params(docker_build_source_name, path, {"docker_host" => DOCKER_BUILD_SOURCE_SOCKET}))
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal(
      "Requested build path #{path} could not be found or you do not have access.")
  end

  it "builds the context and reports the daemon's output stream" do
    skip("no Docker-API socket at #{DOCKER_BUILD_SOURCE_SOCKET_PATH}") unless docker_build_source_socket?
    path = PluginSpecHelper.tmp_path("buildable-context")
    Dir.mkdir_p(path)
    File.write(File.join(path, "Dockerfile"), "FROM scratch\nLABEL krikri-spec-issue2527=1\n")
    reference = "#{docker_build_source_name}:1"

    begin
      result = PluginSpecHelper.run("docker_image",
        docker_build_source_params(docker_build_source_name, path, {"docker_host" => DOCKER_BUILD_SOURCE_SOCKET}))
      result.as_h.keys.to_a.must_equal(["changed", "actions", "image", "stdout", "failed"])
      result["changed"].as_bool.must_equal(true)
      result["actions"].as_a.map(&.as_s).must_equal(
        ["Built image #{reference} from #{path}"])
      result["stdout"].as_s.must_include("FROM scratch")
      result["image"]["Id"].as_s.must_include("sha256:")
    ensure
      if Process.find_executable("podman")
        Process.run("podman", ["rmi", reference],
          output: Process::Redirect::Close, error: Process::Redirect::Close)
      end
    end
  end

  it "fails an empty build path with real's own source-check wording" do
    skip("no Docker-API socket at #{DOCKER_BUILD_SOURCE_SOCKET_PATH}") unless docker_build_source_socket?

    result = PluginSpecHelper.run("docker_image",
      docker_build_source_params(docker_build_source_name, "", {"docker_host" => DOCKER_BUILD_SOURCE_SOCKET}))
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal(
      %(If "source" is set to "build", the "build.path" option must be specified.))
  end

  it "leaves .dockerignore-matched members out of the build context" do
    path = PluginSpecHelper.tmp_path("ignored-build-context")
    Dir.mkdir_p(path)
    File.write(File.join(path, "Dockerfile"), "FROM scratch\n")
    File.write(File.join(path, "keep.txt"), "keep\n")
    File.write(File.join(path, "secret.txt"), "secret\n")
    File.write(File.join(path, ".dockerignore"), "secret.txt\n")

    context = Krikri::PluginHelpers::DockerBuildApi.context_tar(path, nil)
    context.bytes.includes?("keep.txt").must_equal(true)
    context.bytes.includes?("secret.txt").must_equal(false)
    context.dockerfile.must_be_nil
  end
end
