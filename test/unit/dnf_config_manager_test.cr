require "../minitest_helper"
require "../../src/krikri/plugin_helpers/dnf_config_manager"

# Issue #2424 (cmusei.silk / cmusei.fixbuf on rocky): the role's "Ensure the
# crb repository is enabled on rockylinux & alma" is a
# community.general.dnf_config_manager task, and skipping it as an
# unimplemented plugin made the role's next `package:` task fail on the
# packages only crb carries. The plugin is a full port of the module's own
# python, which is nothing but `dnf repolist`/`dnf config-manager` calls, so
# what the module decides - the repolist parse, the sorting of the two
# returned lists, the argv of each call - is pinned here; the in-process
# "no /usr/bin/dnf" branch is pinned by the
# 2424-cmusei-fixbuf-crb-repository-dnf-config-manager corpus case, and the
# changed/ok branches were live-verified on a Rocky 9 container.
private DnfCM = Krikri::PluginHelpers::DnfConfigManager

# `dnf repolist --all --verbose`'s shape on Rocky 9 (dnf 4.14.0): a
# Repo-id/Repo-name/Repo-status triple per repo, then whatever else that
# repo's state adds, and a trailing totals line.
private REPOLIST_2424 = <<-OUT
  DNF version: 4.14.0
  cachedir: /var/cache/dnf
  Repo-id            : baseos
  Repo-name          : Rocky Linux 9 - BaseOS
  Repo-status        : enabled
  Repo-revision      : 9.9
  Repo-filename      : /etc/yum.repos.d/rocky.repo

  Repo-id            : crb
  Repo-name          : Rocky Linux 9 - CRB
  Repo-status        : disabled
  Repo-mirrors       : https://mirrors.rockylinux.org/mirrorlist?arch=x86_64&repo=CRB-9
  Repo-filename      : /etc/yum.repos.d/rocky.repo

  Repo-id            : appstream
  Repo-name          : Rocky Linux 9 - AppStream
  Repo-status        : disabled
  Total packages: 8852
  OUT

describe "dnf_config_manager (issue 2424)" do
  it "folds each Repo-id/Repo-status pair into a state map, in dnf's own order" do
    DnfCM.parse_repo_states(REPOLIST_2424).to_a.must_equal([
      {"baseos", "enabled"},
      {"crb", "disabled"},
      {"appstream", "disabled"},
    ])
  end

  it "refuses a second Repo-id before the first one's Repo-status" do
    error = assert_raises(Krikri::PluginHelpers::DnfConfigManager::ParseError) do
      DnfCM.parse_repo_states("Repo-id            : crb\nRepo-id            : crb-debug\n")
    end
    error.message.must_equal("dnf repolist parse failure: parsed another repo id before next status")
  end

  it "refuses a Repo-status that no Repo-id introduced" do
    error = assert_raises(Krikri::PluginHelpers::DnfConfigManager::ParseError) do
      DnfCM.parse_repo_states("Repo-status        : enabled\n")
    end
    error.message.must_equal("dnf repolist parse failure: parsed status before repo id")
  end

  it "sorts each returned list so dnf's printing order cannot move the result" do
    DnfCM.pack_repo_states({
      "saphana"          => "disabled",
      "appstream"        => "enabled",
      "baseos"           => "enabled",
      "appstream-source" => "disabled",
    }).must_equal({
      "enabled"  => ["appstream", "baseos"],
      "disabled" => ["appstream-source", "saphana"],
    })
  end

  it "spells the two dnf calls the way the module does" do
    DnfCM.repolist_args.must_equal(["repolist", "--all", "--verbose"])
    # One call for every repo that needs it, never one call per repo.
    DnfCM.set_state_args(["crb", "crb-debug"], "enabled").must_equal(
      ["config-manager", "--assumeyes", "--set-enabled", "crb", "crb-debug"])
    DnfCM.set_state_args(["crb"], "disabled").must_equal(
      ["config-manager", "--assumeyes", "--set-disabled", "crb"])
  end

  it "validates state before touching the dnf binary, as AnsibleModule does" do
    result = PluginSpecHelper.run("dnf_config_manager", {"name" => "crb", "state" => "bogus"})
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("value of state must be one of: enabled, disabled, got: bogus")
  end

  it "quotes the invoking spelling in the unsupported-parameters message" do
    result = PluginSpecHelper.run("dnf_config_manager", {"name" => "crb", "bogus" => "1"})
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal(
      "Unsupported parameters for (community.general.dnf_config_manager) module: bogus. " \
      "Supported parameters include: name, state.")
  end

  it "fails main()'s hard-coded binary check with the module's own wording" do
    skip "this host has /usr/bin/dnf" if File.exists?(Krikri::PluginHelpers::DnfConfigManager::DNF_BIN)

    result = PluginSpecHelper.run("dnf_config_manager", {"name" => "crb", "state" => "enabled"})
    result["failed"].as_bool.must_equal(true)
    # NOT get_bin_path's `Failed to find required executable "dnf" in paths:
    # ...`: community.general 12.5.0 (the release krikri pins) checks a
    # hard-coded path, and v13.1.0's PATH lookup is a later change.
    result["msg"].as_s.must_equal("/usr/bin/dnf was not found")
  end
end
