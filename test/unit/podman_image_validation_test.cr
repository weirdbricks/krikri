require "../minitest_helper"

# Pins plugins/podman_image.cr's argument-validation surface against real
# containers.podman.podman_image's AnsibleModule setup (source-verified
# against the module's main() argument_spec; live-diffed vs
# ansible-playbook via the podman-diff podman_image_edge_cases harness -
# Ansible runs all of this BEFORE the podman executable probe, the only
# byte-comparable surface without a podman binary):
#
# - required name
# - state choices render in declaration order (absent, present, build,
#   quadlet)
# - pull/push/force/validate_certs bool conversion
# - username/password required-together, auth_file/username and
#   auth_file/password mutual exclusions
# - build (it has suboptions) fails a non-dict with the BARE
#   check_type_dict wording, not the wrapped "argument ... is of type" one
# - the spec is the GALAXY-release one: pull_policy/retry/retry_delay are
#   main-only, Ansible rejects them with Unsupported parameters (live-
#   verified); unsupported params render spec keys sorted then ONE
#   trailing parenthetical holding every alias sorted
#
# The release pinned here is containers.podman 1.17.0, the snapshot krikri's
# baked tables captured and the version every round installs. 1.20.2 added
# `platform` and an arch/platform mutual exclusion; modelling them made a
# task carrying both fail on the exclusion where the pinned release reports
# its own first failure (issue #2186).
describe "podman_image plugin argument validation" do
  it "fails without name" do
    result = PluginSpecHelper.run("podman_image", {} of String => String)

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("missing required arguments: name")
  end

  it "fails an invalid state choice in declaration order" do
    result = PluginSpecHelper.run("podman_image", {"name" => "krikri/img", "state" => "banana"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("value of state must be one of: absent, present, build, quadlet, got: banana")
  end

  it "rejects pull_policy as unsupported (galaxy-release spec has no such param)" do
    result = PluginSpecHelper.run("podman_image", {"name" => "krikri/img", "pull_policy" => "banana"})

    result["failed"].as_bool.must_equal(true)
    expect(str_starts_with?(result["msg"].as_s, "Unsupported parameters for (containers.podman.podman_image) module: pull_policy. " \
                                                "Supported parameters include: arch, auth_file, build, ca_cert_dir, executable, " \
                                                "force, name, password, path, pull, pull_extra_args, push, push_args, " \
                                                "quadlet_dir, quadlet_file_mode, quadlet_filename, quadlet_options, state, tag, " \
                                                "username, validate_certs (")).must_equal(true)
  end

  it "fails a non-boolean force with parameters.py wording" do
    result = PluginSpecHelper.run("podman_image", {"name" => "krikri/img", "force" => "banana"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("argument 'force' is of type str and we were unable to convert to bool: " \
                                    "The value 'banana' is not a valid boolean. Valid booleans include: ")
  end

  it "fails username without password (required_together)" do
    result = PluginSpecHelper.run("podman_image", {"name" => "krikri/img", "username" => "krikri"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("parameters are required together: username, password")
  end

  it "fails auth_file + username (mutually exclusive)" do
    result = PluginSpecHelper.run("podman_image", {
      "name"      => "krikri/img",
      "auth_file" => "/tmp/auth.json",
      "username"  => "krikri",
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("parameters are mutually exclusive: auth_file|username")
  end

  it "fails platform as unsupported (the pinned 1.17.0 spec has no such param)" do
    result = PluginSpecHelper.run("podman_image", {
      "name"     => "krikri/img",
      "arch"     => "amd64",
      "platform" => "linux/amd64",
    })

    result["failed"].as_bool.must_equal(true)
    expect(str_starts_with?(result["msg"].as_s,
      "Unsupported parameters for (containers.podman.podman_image) module: platform. ")).must_equal(true)
  end

  it "fails a plain-string build with the bare check_type_dict wording" do
    result = PluginSpecHelper.run("podman_image", {"name" => "krikri/img", "build" => "banana"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("dictionary requested, could not parse JSON or key=value")
  end

  it "fails a non-integer retry as unsupported (galaxy-release spec has no such param)" do
    result = PluginSpecHelper.run("podman_image", {"name" => "krikri/img", "retry" => "banana"})

    result["failed"].as_bool.must_equal(true)
    expect(str_starts_with?(result["msg"].as_s, "Unsupported parameters for (containers.podman.podman_image) module: retry. ")).must_equal(true)
  end

  # Issue #2634: a build/push_args SUBOPTION typo is rejected by the same
  # argument-spec pass, and the "Supported parameters include:" list real
  # prints is that parent option's own suboptions (push_args' dest also
  # names its `destination` alias). Live-verified vs 2.21.6 +
  # containers.podman 1.17.0.
  it "rejects a build suboption with build's own suboption list" do
    result = PluginSpecHelper.run("podman_image", {
      "name" => "krikri/img", "build" => %({"bogus":1}),
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Unsupported parameters for (containers.podman.podman_image) module: build.bogus. " \
                                  "Supported parameters include: annotation, cache, container_file, extra_args, file, " \
                                  "force_rm, format, rm, target, volume.")
  end

  it "rejects a push_args suboption with push_args' own suboption list" do
    result = PluginSpecHelper.run("podman_image", {
      "name" => "krikri/img", "push_args" => %({"bogus2":2}),
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Unsupported parameters for (containers.podman.podman_image) module: push_args.bogus2. " \
                                  "Supported parameters include: compress, dest, extra_args, format, remove_signatures, " \
                                  "sign_by, transport (destination).")
  end

  it "rejects unsupported parameters with the all-aliases parenthetical" do
    result = PluginSpecHelper.run("podman_image", {"name" => "krikri/img", "banana" => "x"})

    result["failed"].as_bool.must_equal(true)
    expect(str_ends_with?(result["msg"].as_s, "Supported parameters include: arch, auth_file, build, ca_cert_dir, executable, " \
                                              "force, name, password, path, pull, pull_extra_args, push, push_args, " \
                                              "quadlet_dir, quadlet_file_mode, quadlet_filename, quadlet_options, state, tag, " \
                                              "username, validate_certs (authfile, build_args, buildargs, tls_verify, tlsverify).")).must_equal(true)
  end
end

# Issue #3390: build/push_args suboptions go through real's
# _validate_sub_spec (types in declaration order, then choices, after
# required_together, unsupported keys still last). These messages are
# live-verified vs ansible-core 2.21.6 + containers.podman 1.17.0 and
# pinned byte-for-byte by the 3390 corpus case; the bool list order is
# the one member each probe expects, so assert the stable prefix/suffix.
describe "podman_image plugin suboption validation" do
  it "rejects a bad build format choice found in build" do
    result = PluginSpecHelper.run("podman_image", {
      "name" => "krikri/img", "build" => %({"format":"banana"}),
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("value of format must be one of: oci, docker, got: banana found in build")
  end

  it "rejects a bad push_args transport choice found in push_args" do
    result = PluginSpecHelper.run("podman_image", {
      "name" => "krikri/img", "push_args" => %({"transport":"banana"}),
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("value of transport must be one of: dir, docker-archive, docker-daemon, oci-archive, ostree, docker, got: banana found in push_args")
  end

  it "rejects a non-bool build cache found in build" do
    result = PluginSpecHelper.run("podman_image", {
      "name" => "krikri/img", "build" => %({"cache":"banana"}),
    })

    result["failed"].as_bool.must_equal(true)
    expect(str_starts_with?(result["msg"].as_s,
      "argument 'cache' is of type str found in 'build'. and we were unable to convert to bool: " \
      "The value 'banana' is not a valid boolean.")).must_equal(true)
  end

  it "rejects a non-bool push_args compress found in push_args" do
    result = PluginSpecHelper.run("podman_image", {
      "name" => "krikri/img", "push_args" => %({"compress":"banana"}),
    })

    result["failed"].as_bool.must_equal(true)
    expect(str_starts_with?(result["msg"].as_s,
      "argument 'compress' is of type str found in 'push_args'. and we were unable to convert to bool: " \
      "The value 'banana' is not a valid boolean.")).must_equal(true)
  end

  it "rejects a non-dict build annotation found in build" do
    result = PluginSpecHelper.run("podman_image", {
      "name" => "krikri/img", "build" => %({"annotation":"banana"}),
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("argument 'annotation' is of type str found in 'build'. and we were unable to convert to dict: dictionary requested, could not parse JSON or key=value")
  end

  it "checks suboption types before choices (annotation before format)" do
    result = PluginSpecHelper.run("podman_image", {
      "name" => "krikri/img", "build" => %({"annotation":"banana","format":"banana"}),
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("argument 'annotation' is of type str found in 'build'. and we were unable to convert to dict: dictionary requested, could not parse JSON or key=value")
  end

  it "checks required_together before suboptions" do
    result = PluginSpecHelper.run("podman_image", {
      "name" => "krikri/img", "username" => "krikri", "build" => %({"format":"banana"}),
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("parameters are required together: username, password")
  end

  it "checks state choices before suboptions" do
    result = PluginSpecHelper.run("podman_image", {
      "name" => "krikri/img", "state" => "banana", "build" => %({"format":"banana"}),
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("value of state must be one of: absent, present, build, quadlet, got: banana")
  end
end
