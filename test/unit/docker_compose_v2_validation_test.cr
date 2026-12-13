require "../minitest_helper"

# Pins plugins/docker_compose_v2.cr's argument-validation surface against
# real community.docker.docker_compose_v2's AnsibleModule setup
# (source-verified against the collection's _compose_v2.py module_utils +
# ansible-core's arg_spec.ArgumentSpecValidator.validate order):
#
# - required_one_of (definition, project_src) when neither is given
# - choices render in argument_spec declaration order (state is
#   "absent, present, stopped, restarted")
# - remove_images is choices-validated [all, local]
# - required_by: definition requires project_name ("missing parameter(s)
#   required by 'definition': project_name")
# - mutually_exclusive: (definition, project_src) and (definition, files)
#   ("parameters are mutually exclusive: definition|project_src")
# - timeout/wait_timeout are type-converted int, definition/scale are
#   dict, with parameters.py's exact wording
describe "docker_compose_v2 plugin argument validation" do
  it "fails without definition or project_src (required_one_of)" do
    result = PluginSpecHelper.run("docker_compose_v2", {"state" => "present"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("one of the following is required: definition, project_src")
  end

  it "fails an invalid state choice in declaration order" do
    result = PluginSpecHelper.run("docker_compose_v2", {
      "project_src" => "/tmp/x",
      "state"       => "banana",
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("value of state must be one of: absent, present, stopped, restarted, got: banana")
  end

  it "fails an invalid pull choice" do
    result = PluginSpecHelper.run("docker_compose_v2", {
      "project_src" => "/tmp/x",
      "pull"        => "banana",
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("value of pull must be one of: always, missing, never, policy, got: banana")
  end

  it "fails an invalid remove_images choice" do
    result = PluginSpecHelper.run("docker_compose_v2", {
      "project_src"   => "/tmp/x",
      "state"         => "absent",
      "remove_images" => "banana",
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("value of remove_images must be one of: all, local, got: banana")
  end

  it "fails definition without project_name (required_by)" do
    result = PluginSpecHelper.run("docker_compose_v2", {
      "definition" => %({"services": {"foo": {"image": "alpine"}}}),
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("missing parameter(s) required by 'definition': project_name")
  end

  it "fails definition + project_src (mutually exclusive)" do
    result = PluginSpecHelper.run("docker_compose_v2", {
      "project_src"  => "/tmp/x",
      "project_name" => "krikri",
      "definition"   => %({"services": {"foo": {"image": "alpine"}}}),
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("parameters are mutually exclusive: definition|project_src")
  end

  it "fails definition + files (mutually exclusive)" do
    result = PluginSpecHelper.run("docker_compose_v2", {
      "project_name" => "krikri",
      "files"        => "compose.yaml",
      "definition"   => %({"services": {"foo": {"image": "alpine"}}}),
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("parameters are mutually exclusive: definition|files")
  end

  # Issue #2507's pair, through the sibling module over the same
  # BaseComposeManager: _common_cli.py's docker_host|cli_context leads the
  # merged list, so it wins over the required_one_of gate below.
  it "fails docker_host + cli_context before the project gate" do
    result = PluginSpecHelper.run("docker_compose_v2", {
      "docker_host" => "hjxyri",
      "cli_context" => "fsahnk",
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("parameters are mutually exclusive: docker_host|cli_context")
  end

  # Issue #2676: count_terms intersects parameter KEYS, so an explicitly
  # null docker_host: still counts beside cli_context: (live-verified vs
  # 2.21.6 - the demoted "" the plugin binary sees for a null param must
  # not read as "not given"). The alias spelling counts too: real's
  # _handle_aliases copies docker_url: onto docker_host before ME.
  it "fails cli_context + explicit-null docker_host (mutually exclusive)" do
    result = PluginSpecHelper.run_raw("docker_compose_v2", {
      "cli_context" => JSON::Any.new("default"),
      "docker_host" => JSON::Any.new(nil),
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("parameters are mutually exclusive: docker_host|cli_context")
  end

  it "fails cli_context + docker_url alias (mutually exclusive)" do
    result = PluginSpecHelper.run("docker_compose_v2", {
      "cli_context" => "default",
      "docker_url"  => "unix:///x.sock",
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("parameters are mutually exclusive: docker_host|cli_context")
  end

  # Issue #2676's fallback half: _common_cli's docker_host env_fallback
  # runs before ME in real, so a task environment: DOCKER_HOST beside
  # cli_context: fails the pair - the plugin sees the overlay, the
  # executor's validator sees substituted_env, both must agree.
  it "fails cli_context + DOCKER_HOST task environment (mutually exclusive)" do
    result = PluginSpecHelper.run("docker_compose_v2", {
      "cli_context"  => "default",
      "_environment" => %({"DOCKER_HOST": "unix:///run/user/1000/podman/podman.sock"}),
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("parameters are mutually exclusive: docker_host|cli_context")
  end

  it "fails a lone client_cert as required together, before required_one_of" do
    result = PluginSpecHelper.run("docker_compose_v2", {
      "cert_path" => "/tmp/kpg-work/out3.cfg",
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("parameters are required together: client_cert, client_key")
  end

  it "fails a non-integer timeout with the type-conversion wording" do
    result = PluginSpecHelper.run("docker_compose_v2", {
      "project_src" => "/tmp/x",
      "timeout"     => "banana",
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal(
      "argument 'timeout' is of type <class 'str'> and we were unable to convert to int: " \
      "<class 'str'> cannot be converted to an int"
    )
  end

  it "accepts a string-integer timeout" do
    result = PluginSpecHelper.run("docker_compose_v2", {
      "project_src" => "/nonexistent-krikri-dir",
      "timeout"     => "30",
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.wont_include("unable to convert")
  end

  # A YAML int past Int64 is a native Python int, and real's int conversion
  # is Decimal-based, so it passes and reaches the CLI (issue #1980).
  it "accepts a marked bigint timeout" do
    result = PluginSpecHelper.run("docker_compose_v2", {
      "project_src" => "/nonexistent-krikri-dir",
      "timeout"     => Krikri.bigint_sentinel("999999999999999999999999"),
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.wont_include("unable to convert")
  end

  it "fails a non-dict scale with the type-conversion wording" do
    result = PluginSpecHelper.run("docker_compose_v2", {
      "project_src" => "/tmp/x",
      "scale"       => "banana",
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal(
      "argument 'scale' is of type <class 'str'> and we were unable to convert to dict: " \
      "dictionary requested, could not parse JSON or key=value"
    )
  end

  it "fails a JSON-list scale with the list wording" do
    result = PluginSpecHelper.run("docker_compose_v2", {
      "project_src" => "/tmp/x",
      "scale"       => %(["banana"]),
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal(
      "argument 'scale' is of type <class 'list'> and we were unable to convert to dict: " \
      "<class 'list'> cannot be converted to a dict"
    )
  end

  it "fails a non-dict definition with the type-conversion wording" do
    result = PluginSpecHelper.run("docker_compose_v2", {
      "project_name" => "krikri",
      "definition"   => "banana",
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal(
      "argument 'definition' is of type <class 'str'> and we were unable to convert to dict: " \
      "dictionary requested, could not parse JSON or key=value"
    )
  end
end
