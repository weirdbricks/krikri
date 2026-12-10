require "../minitest_helper"

# Pins plugins/docker_image_build.cr's argument-validation surface against
# real community.docker.docker_image_build's AnsibleModule setup
# (source-verified against the collection's docker_image_build.py +
# ansible-core 2.14's arg_spec.ArgumentSpecValidator.validate order; the
# podman-diff docker_image_build_edge_cases harness ran every case against
# ansible-playbook in a throwaway container):
#
# - required name+path render together, sorted ("missing required
#   arguments: name, path") - krikri previously failed one-param-at-a-time
#   with its own "Missing required parameter: name" wording, and checked
#   the path directory BEFORE any of the argument-spec validation, so an
#   invalid rebuild/pull/secret reported the path error instead
# - _list_no_log_values runs FIRST and itself fails a non-dict
#   secrets/outputs element with bare check_type_dict wording
#   ("dictionary requested, could not parse JSON or key=value")
# - sub-spec validation (secrets/outputs): required id/type, type choices
#   in declaration order, required_if ("type is value but all of the
#   following are missing: value"), mutually_exclusive ("parameters are
#   mutually exclusive: src|env|value") - each suffixed " found in
#   secrets"/" found in outputs"
# - secrets[].value is no_log: its value is blanked to 8 asterisks
#   everywhere in the final message, including inside ordinary words
#   (real B11: "mutually exclusi********e: src|en********|********alue")
# - pull/nocache are bool-converted with parameters.py's wording; the
#   Valid-booleans list order is a Python set iteration in real
#   (differs between processes), so only the wording shape is pinned
describe "docker_image_build plugin argument validation" do
  # Mirrors real's own precondition chain for the check below (see
  # PluginHelpers::DockerCliProbe.buildx_check): the `docker info
  # --format` probe must succeed (a live daemon) AND report the buildx
  # client plugin in ClientInfo.Plugins, or the module fails at that
  # gate before ever reaching the path validation this spec pins.
  def docker_info_probe_ok_with_buildx?
    return false unless Process.find_executable("docker")
    info_json = IO::Memory.new
    status = Process.run("docker", ["info", "--format", "{{ json . }}"],
      output: info_json, error: Process::Redirect::Close)
    return false unless status.success?
    info_json.to_s.includes?("\"buildx\"")
  rescue
    false
  end

  it "lists both missing required arguments, sorted" do
    result = PluginSpecHelper.run("docker_image_build", {"tag" => "latest"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("missing required arguments: name, path")
  end

  it "reports missing name alone when path is present" do
    result = PluginSpecHelper.run("docker_image_build", {"path" => "/tmp/krikri-build"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("missing required arguments: name")
  end

  # The other CLI-client module sharing _common_cli.py's groups, so the one
  # consolidated check is exercised here as well as through the compose pair
  # (issue #2507).
  it "fails docker_host + cli_context (mutually exclusive)" do
    result = PluginSpecHelper.run("docker_image_build", {
      "docker_host" => "hjxyri",
      "cli_context" => "fsahnk",
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("parameters are mutually exclusive: docker_host|cli_context")
  end

  it "fails a lone client_key as required together, under its alias" do
    result = PluginSpecHelper.run("docker_image_build", {
      "name"     => "krikri/test",
      "path"     => "/tmp/krikri-build",
      "key_path" => "/tmp/kpg-work/out3.cfg",
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("parameters are required together: client_cert, client_key")
  end

  it "fails an invalid rebuild choice before the path check" do
    result = PluginSpecHelper.run("docker_image_build", {
      "name"    => "krikri/test",
      "path"    => "/tmp/krikri-no-such-dir",
      "rebuild" => "banana",
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("value of rebuild must be one of: never, always, got: banana")
  end

  it "fails a non-boolean pull with parameters.py wording" do
    result = PluginSpecHelper.run("docker_image_build", {
      "name" => "krikri/test",
      "path" => "/tmp/krikri-no-such-dir",
      "pull" => "banana",
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("argument 'pull' is of type <class 'str'> and we were unable to convert to bool: " \
                                    "The value 'banana' is not a valid boolean. Valid booleans include: ")
  end

  it "fails a non-boolean nocache with parameters.py wording" do
    result = PluginSpecHelper.run("docker_image_build", {
      "name"    => "krikri/test",
      "path"    => "/tmp/krikri-no-such-dir",
      "nocache" => "banana",
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("argument 'nocache' is of type <class 'str'> and we were unable to convert to bool: " \
                                    "The value 'banana' is not a valid boolean.")
  end

  it "fails a secret missing its required type" do
    result = PluginSpecHelper.run("docker_image_build", {
      "name"    => "krikri/test",
      "path"    => "/tmp/krikri-no-such-dir",
      "secrets" => %([{"id": "mysecret"}]),
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("missing required arguments: type found in secrets")
  end

  it "fails a secret missing its required id" do
    result = PluginSpecHelper.run("docker_image_build", {
      "name"    => "krikri/test",
      "path"    => "/tmp/krikri-no-such-dir",
      "secrets" => %([{"type": "file"}]),
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("missing required arguments: id found in secrets")
  end

  it "fails an invalid secret type choice" do
    result = PluginSpecHelper.run("docker_image_build", {
      "name"    => "krikri/test",
      "path"    => "/tmp/krikri-no-such-dir",
      "secrets" => %([{"id": "mysecret", "type": "banana"}]),
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("value of type must be one of: file, env, value, got: banana found in secrets")
  end

  it "fails type=value without value via required_if" do
    result = PluginSpecHelper.run("docker_image_build", {
      "name"    => "krikri/test",
      "path"    => "/tmp/krikri-no-such-dir",
      "secrets" => %([{"id": "mysecret", "type": "value"}]),
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("type is value but all of the following are missing: value found in secrets")
  end

  it "fails secret src+value as mutually exclusive, no_log-blanking the secret value" do
    result = PluginSpecHelper.run("docker_image_build", {
      "name"    => "krikri/test",
      "path"    => "/tmp/krikri-no-such-dir",
      "secrets" => %([{"id": "mysecret", "type": "file", "src": "/tmp/f", "value": "v"}]),
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("parameters are mutually exclusi********e: src|en********|********alue found in secrets")
  end

  it "fails an invalid output type choice" do
    result = PluginSpecHelper.run("docker_image_build", {
      "name"    => "krikri/test",
      "path"    => "/tmp/krikri-no-such-dir",
      "outputs" => %([{"type": "banana"}]),
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("value of type must be one of: local, tar, oci, docker, image, got: banana found in outputs")
  end

  it "fails output type=local without dest via required_if" do
    result = PluginSpecHelper.run("docker_image_build", {
      "name"    => "krikri/test",
      "path"    => "/tmp/krikri-no-such-dir",
      "outputs" => %([{"type": "local"}]),
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("type is local but all of the following are missing: dest found in outputs")
  end

  it "fails output dest+name as mutually exclusive" do
    result = PluginSpecHelper.run("docker_image_build", {
      "name"    => "krikri/test",
      "path"    => "/tmp/krikri-no-such-dir",
      "outputs" => %([{"type": "local", "dest": "/tmp/d", "name": ["n"]}]),
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("parameters are mutually exclusive: dest|name found in outputs")
  end

  it "fails a plain-string secrets value in the no_log pass with bare check_type_dict wording" do
    result = PluginSpecHelper.run("docker_image_build", {
      "name"    => "krikri/test",
      "path"    => "/tmp/krikri-no-such-dir",
      "secrets" => "banana",
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("dictionary requested, could not parse JSON or key=value")
  end

  it "rejects a top-level parameter outside the argument_spec (deferred to last)" do
    result = PluginSpecHelper.run("docker_image_build", {
      "name"   => "krikri/test",
      "path"   => "/tmp/krikri-no-such-dir",
      "banana" => "x",
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Unsupported parameters for (community.docker.docker_image_build) module: banana. " \
                                  "Supported parameters include: api_version, args, ca_path, cache_from, cli_context, " \
                                  "client_cert, client_key, docker_cli, docker_host, dockerfile, etc_hosts, labels, name, " \
                                  "network, nocache, outputs, path, platform, pull, rebuild, secrets, shm_size, tag, " \
                                  "target, tls, tls_hostname, validate_certs (ca_cert, cacert_path, cert_path, " \
                                  "docker_api_version, docker_url, key_path, tls_ca_cert, tls_client_cert, " \
                                  "tls_client_key, tls_verify).")
  end

  # __krikri_remote_tty rides with every remote dispatch as engine
  # bookkeeping (issue #1728/#1771); real docker_image_build never sees it,
  # so validation must not fail the task over it.
  it "does not reject the executor's __krikri_remote_tty remote-dispatch marker" do
    result = PluginSpecHelper.run("docker_image_build", {
      "name"                => "krikri/test",
      "path"                => "/tmp/krikri-no-such-dir",
      "__krikri_remote_tty" => "1",
    })

    # Past argument validation the plugin fails on this box's docker CLI /
    # missing path, so only the validation message matters here.
    msg = result["msg"]?.try(&.as_s) || ""
    msg.includes?("Unsupported parameters").must_equal(false)
    msg.includes?("__krikri_remote_tty").must_equal(false)
  end

  it "fails a nonexistent path directory only after validation passed" do
    # With `docker` being podman's shim the CLI probe (community.docker's
    # "Cannot determine Docker client information. Are you maybe using
    # podman instead of docker?") fails first - same as real - so the
    # path check is only reachable against a real Docker CLI.
    docker_version = (`docker --version 2>&1` rescue "")
    skip "docker CLI is podman here; the path check is behind the CLI probe" if docker_version.downcase.includes?("podman")
    skip "this docker CLI's info probe fails or reports no buildx plugin (no live daemon, or no buildx installed), so real's buildx gate fires before the path check" unless docker_info_probe_ok_with_buildx?

    result = PluginSpecHelper.run("docker_image_build", {
      "name" => "krikri/test",
      "path" => "/tmp/krikri-no-such-dir",
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("\"/tmp/krikri-no-such-dir\" is not an existing directory")
  end
end
