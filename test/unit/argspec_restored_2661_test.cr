require "../minitest_helper"
require "../../src/krikri/argspec_validator"

# Issue #2661: fifteen native modules had no entry in data/argspecs.json
# (the sixteenth, community.rabbitmq.rabbitmq_plugin, already had one), so
# the controller-side ArgspecValidator never ran for them and a typo'd
# option reached the plugin unvalidated - several plugins had no
# unsupported-parameter check of their own at all. The entries are restored
# from the pinned snapshot (scripts/gen_argspecs.py --skip-probe against
# community.general 12.5.0, community.docker 5.2.1, containers.podman
# 1.17.0), and the corpus case 2661-argspec-unsupported-parameters replays
# one bogus-parameter task per module end to end; this pins the table
# entries those failures come from.
RESTORED_2661 = %w[
  ansible.builtin.deploy_helper
  ansible.builtin.homebrew_cask
  community.docker.docker_volume
  community.general.dconf
  community.general.deploy_helper
  community.general.dnf_config_manager
  community.general.flatpak
  community.general.flatpak_remote
  community.general.homebrew
  community.general.homebrew_cask
  community.general.osx_defaults
  community.general.redis
  community.general.zfs
  community.general.zypper
  containers.podman.podman_container
  community.rabbitmq.rabbitmq_plugin
]

describe "issue #2661 restored argument specs" do
  it "carries an entry for every module the issue lists" do
    RESTORED_2661.each do |fqcn|
      entry = Krikri::ArgspecValidator.entry(fqcn)
      entry.wont_be_nil("data/argspecs.json has no entry for #{fqcn}")
      entry.as(JSON::Any).as_h["options"].as_h.empty?.must_equal(
        false, "#{fqcn}'s entry declares no options")
    end
  end

  it "rejects a bogus parameter for each restored module" do
    # docker_volume is the one exception the corpus case also carries: its
    # entry is no_validate because the plugin runs the check chain over
    # native values (#2638), so the generic validator must stay out.
    RESTORED_2661.reject { |fqcn| fqcn == "community.docker.docker_volume" }.each do |fqcn|
      failure = Krikri::ArgspecValidator.validate(
        fqcn, fqcn,
        {"bogus_param_xyz" => "1"},
        {"ansible_connection" => JSON::Any.new("local")})
      failure.wont_be_nil("#{fqcn} accepted a bogus parameter")
      msg = failure.as(Krikri::ArgspecValidator::Failure).msg
      # A missing-required error legitimately beats the unsupported check
      # (AnsibleModule's order) for modules with required options; what
      # must never happen is acceptance.
      if msg.starts_with?("missing required") || msg.includes?("all of the following are missing")
        (msg.starts_with?("missing required") || msg.includes?("all of the following are missing")).must_equal(true)
      else
        msg.starts_with?("Unsupported parameters for (").must_equal(true, "#{fqcn}: #{msg}")
      end
    end
  end

  it "keeps docker_volume's plugin-owned validation (no_validate)" do
    entry = Krikri::ArgspecValidator.entry("community.docker.docker_volume")
    entry.as(JSON::Any).as_h["no_validate"]?.try(&.as_bool?).must_equal(true)
    failure = Krikri::ArgspecValidator.validate(
      "community.docker.docker_volume", "community.docker.docker_volume",
      {"volume_name" => "v", "bogus_param_xyz" => "1"},
      {"ansible_connection" => JSON::Any.new("local")})
    failure.must_be_nil
  end

  it "names the FQCN when rejecting a bogus zypper parameter" do
    failure = Krikri::ArgspecValidator.validate(
      "community.general.zypper", "community.general.zypper",
      {"name" => "dummyval", "bogus_param_xyz" => "1"},
      {"ansible_connection" => JSON::Any.new("local")})
    failure.as(Krikri::ArgspecValidator::Failure).msg.must_equal(
      "Unsupported parameters for (community.general.zypper) module: bogus_param_xyz. " \
      "Supported parameters include: allow_vendor_change, auto_import_keys, clean_deps, " \
      "disable_gpg_check, disable_recommends, extra_args, extra_args_precommand, force, " \
      "force_resolution, name, oldpackage, quiet, replacefiles, simple_errors, " \
      "skip_post_errors, state, type, update_cache (pkg, refresh).")
  end
end
