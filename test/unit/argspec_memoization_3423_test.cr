require "../minitest_helper"
require "../../src/krikri/argspec_validator"

# Issue #3423: alias_map/consumed_keys are memoized per argspec entry
# object instead of being rebuilt on every validate / invocation_args /
# alias_warnings call. These specs pin the memoization's observable
# contract: outputs identical to the pre-memoization derivations,
# including for the synthetic merged entry a fact-delegate produces
# (service -> systemd, whose consumed_by_action gains the delegating
# entry's `use`). Same-entry object identity (and only it) drives the
# cache, so a same-shaped but distinct entry never inherits another's
# memo.
describe "Krikri::ArgspecValidator #3423 per-entry alias/consumed memoization" do
  alias Failure = Krikri::ArgspecValidator::Failure

  it "warns about the second alias when a task spells two aliases of one option" do
    # publish's aliases in declaration order: ports, published,
    # published_ports (containers.podman.podman_container). Ports +
    # published warn about `published` only - the rewrite preserves the
    # original per-option walk's "already present" evolution.
    warnings = Krikri::ArgspecValidator.alias_warnings(
      "containers.podman.podman_container", {"ports" => "8080:80", "published" => "true"})
    warnings.must_equal(["Both option publish and its alias published are set."])
  end

  it "warns about an alias spelled beside its canonical option" do
    warnings = Krikri::ArgspecValidator.alias_warnings(
      "containers.podman.podman_container", {"publish" => "8080:80", "published" => "true"})
    warnings.must_equal(["Both option publish and its alias published are set."])
  end

  it "warns about the third alias when all three aliases are spelled" do
    warnings = Krikri::ArgspecValidator.alias_warnings(
      "containers.podman.podman_container",
      {"ports" => "8080:80", "published" => "true", "published_ports" => "9090:90"})
    warnings.must_equal([
      "Both option publish and its alias published are set.",
      "Both option publish and its alias published_ports are set.",
    ])
  end

  it "returns no alias warnings when no alias is spelled" do
    Krikri::ArgspecValidator.alias_warnings(
      "containers.podman.podman_container", {"name" => "web"}).must_equal([] of String)
    Krikri::ArgspecValidator.alias_warnings(
      "no.such.module_xyz", {"a" => "1"}).must_equal([] of String)
  end

  it "keeps alias_warnings identical across repeated calls (memoized map reuse)" do
    params = {"publish" => "8080:80", "ports" => "8080:80", "published" => "true"}
    first = Krikri::ArgspecValidator.alias_warnings("containers.podman.podman_container", params)
    second = Krikri::ArgspecValidator.alias_warnings("containers.podman.podman_container", params)
    first.must_equal(second)
    first.must_equal([
      "Both option publish and its alias ports are set.",
      "Both option publish and its alias published are set.",
    ])
  end

  it "still consumes `use:` through the memoized merged entry (service -> systemd)" do
    # service's consumed_by_action is ["use"]; the fact-delegate swap to
    # systemd merges it into a synthetic entry whose own memo must carry
    # the merged list - `use` must not surface as unsupported, and the
    # genuine typo still must.
    vars = {
      "ansible_connection" => JSON::Any.new("local"),
      "ansible_facts"      => JSON::Any.new({"service_mgr" => JSON::Any.new("systemd")}),
    } of String => JSON::Any
    ok = Krikri::ArgspecValidator.validate("service", "ansible.builtin.service",
      {"name" => "sshd", "use" => "systemd", "state" => "started"}, vars)
    ok.must_be_nil
    typo = Krikri::ArgspecValidator.validate("service", "ansible.builtin.service",
      {"name" => "sshd", "use" => "systemd", "state" => "started", "bogus_thing" => "1"}, vars)
    typo.as(Failure).msg.must_match(/Unsupported parameters for \(ansible\.legacy\.systemd\) module: bogus_thing\. /)
    # And systemd validated directly (its own, unmerged entry) reports
    # `use` as unsupported - the memo is per entry object, not per shape.
    direct = Krikri::ArgspecValidator.validate("systemd", "ansible.builtin.systemd",
      {"name" => "sshd", "use" => "systemd"}, vars)
    direct.as(Failure).msg.must_match(/Unsupported parameters for \(systemd\) module: use\. /)
  end

  it "returns identical invocation_args across repeated calls (memoized collect_provided)" do
    params = {"dest" => "/tmp/l", "state" => "link"}
    first = Krikri::ArgspecValidator.invocation_args("ansible.builtin.file", params)
    second = Krikri::ArgspecValidator.invocation_args("ansible.builtin.file", params)
    first.must_equal(second)
    first.as(Hash(String, JSON::Any))["dest"].as_s.must_equal("/tmp/l")
    first.as(Hash(String, JSON::Any))["path"].as_s.must_equal("/tmp/l")
  end
end
