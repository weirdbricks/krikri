require "../minitest_helper"
require "../../src/krikri/plugin_helpers/podman_container"

describe Krikri::PluginHelpers::PodmanContainer do
  it "quotes quadlet label/environment values like Python's shlex.quote" do
    Krikri::PluginHelpers::PodmanContainer.python_shlex_quote("plain=value").must_equal("plain=value")
    Krikri::PluginHelpers::PodmanContainer.python_shlex_quote("a b").must_equal("'a b'")
    Krikri::PluginHelpers::PodmanContainer.python_shlex_quote("a'b").must_equal(%q{'a'"'"'b'})
    Krikri::PluginHelpers::PodmanContainer.python_shlex_quote("").must_equal("''")
  end

  it "treats an absent value and a JSON null as equal, like Python's None" do
    null = JSON::Any.new(nil)
    empty = JSON::Any.new("")
    assert Krikri::PluginHelpers::PodmanContainer.json_equal?(nil, null)
    assert Krikri::PluginHelpers::PodmanContainer.json_equal?(null, nil)
    assert Krikri::PluginHelpers::PodmanContainer.json_equal?(nil, nil)
    refute Krikri::PluginHelpers::PodmanContainer.json_equal?(nil, empty)
    refute Krikri::PluginHelpers::PodmanContainer.json_equal?(empty, null)
  end

  it "compares loose versions as podman version gates expect" do
    assert Krikri::PluginHelpers::PodmanContainer.loose_version_compare("4.9.4", "4.0.0") > 0
    assert Krikri::PluginHelpers::PodmanContainer.loose_version_compare("3.4.4", "4.0.0") < 0
    assert Krikri::PluginHelpers::PodmanContainer.loose_version_compare("1.5.0", "1.6.0") < 0
  end

  it "builds the create/run argv in module parameter order with the module's flag shapes" do
    params = {
      "name"       => JSON::Any.new("c1"),
      "image"      => JSON::Any.new("alpine:3.20"),
      "env"        => JSON.parse(%({"A":"1","B":"2"})),
      "publish"    => JSON.parse(%(["8080:80"])),
      "privileged" => JSON::Any.new(true),
      "detach"     => JSON::Any.new(true),
      "network"    => JSON.parse(%(["bridge","host"])),
      "log_opt"    => JSON.parse(%({"max_size":"10m","path":"/p"})),
      "annotation" => JSON.parse(%({"a":"b"})),
      "tmpfs"      => JSON.parse(%({"/run":"size=1g"})),
      "command"    => JSON.parse(%(["echo","hi there"])),
      "cmd_args"   => JSON.parse(%(["--log-level","error"])),
    } of String => JSON::Any
    order = %w[annotation env privileged publish network log_opt tmpfs cmd_args image name detach]
    argv = Krikri::PluginHelpers::PodmanContainer::CommandBuilder.new(
      "run", params, order, "4.9.4").build
    argv.must_equal([
      "run", "--name", "c1",
      "--annotation", "a=b",
      "--env", "A=1", "--env", "B=2",
      "--privileged=True",
      "--publish", "8080:80",
      "--network", "bridge", "--network", "host",
      "--log-opt", "max-size=10m", "--log-opt", "path=/p",
      "--tmpfs", "/run:size=1g",
      "--log-level", "error",
      "--detach=True",
      "alpine:3.20", "echo", "hi there",
    ])
  end

  it "joins old-podman networks with commas and uses the delete flags" do
    params = {
      "name"           => JSON::Any.new("c1"),
      "image"          => JSON::Any.new("alpine:3.20"),
      "network"        => JSON.parse(%(["bridge","host"])),
      "force_delete"   => JSON::Any.new(true),
      "delete_depend"  => JSON::Any.new(true),
      "delete_time"    => JSON::Any.new("5"),
      "delete_volumes" => JSON::Any.new(true),
    } of String => JSON::Any
    order = params.keys
    run = Krikri::PluginHelpers::PodmanContainer::CommandBuilder.new("run", params, order, "3.4.4").build
    run.must_equal(["run", "--name", "c1", "--network", "bridge,host", "alpine:3.20"])
    rm = Krikri::PluginHelpers::PodmanContainer::CommandBuilder.new("delete", params, order, "4.9.4").build
    rm.must_equal(["rm", "--depend", "--time", "5", "--volumes", "--force", "c1"])
  end

  it "writes the ContainerQuadlet content in the module's map order and quoting" do
    params = {
      "name"            => JSON::Any.new("q1"),
      "image"           => JSON::Any.new("alpine:3.20"),
      "label"           => JSON.parse(%({"a b":"c d","q":"it's"})),
      "env"             => JSON.parse(%({"X":"hello world"})),
      "user"            => JSON::Any.new("1000:1000"),
      "security_opt"    => JSON.parse(%(["no-new-privileges","label=disable"])),
      "tty"             => JSON::Any.new(true),
      "systemd"         => JSON::Any.new("true"),
      "quadlet_options" => JSON.parse(%(["AutoUpdate=registry"])),
    } of String => JSON::Any
    content = Krikri::PluginHelpers::PodmanContainer::QuadletBuilder.new(params).content
    content.must_equal(
      "[Container]\nContainerName=q1\nEnvironment='X=hello world'\n" \
      "Group=1000\nImage=alpine:3.20\nLabel='a b=c d'\nLabel='q=it'\"'\"'s'\n" \
      "NoNewPrivileges=true\nUser=1000\nPodmanArgs=--security-opt label=disable\n" \
      "PodmanArgs=--systemd=true\nPodmanArgs=--tty\nAutoUpdate=registry\n")
  end

  it "mutates log_opt's dict key order like diff_generic does" do
    params = {
      "log_opt" => JSON.parse(%({"max_size":"10m","path":"/p","tag":"t"})),
      "detach"  => JSON::Any.new(true),
      "tty"     => JSON::Any.new(false),
    } of String => JSON::Any
    info = JSON.parse(%({"Config":{"CreateCommand":["podman","run","--log-opt","path=/p","--log-opt","tag=t","--log-opt","max-size=10m"],"Tty":false}}))
    diff = Krikri::PluginHelpers::PodmanContainer::Diff.new(params, info, JSON.parse("{}"), "4.9.4", true)
    diff.different.must_equal(false)
    params["log_opt"].as_h.keys.must_equal(["path", "tag", "max-size"])
  end
end
