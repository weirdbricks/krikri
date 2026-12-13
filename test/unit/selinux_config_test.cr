require "../minitest_helper"
require "../../src/krikri/plugin_helpers/selinux_config"

# ansible.posix.selinux's config reading, behavior matched to the module's
# get_config_state/get_config_policy + set_config_policy (issue #2572):
# the ^KEY= anchored first match, no quote handling, Python-None
# rendering for a missing line, and the policy-store existence check.
describe Krikri::PluginHelpers::SelinuxConfig do
  describe ".extract_value" do
    it "reads the first anchored assignment only" do
      lines = ["SELINUX=disabled", "SELINUX=enforcing"]
      Krikri::PluginHelpers::SelinuxConfig.extract_value(lines, "SELINUX").must_equal("disabled")
    end

    it "ignores spaced, commented and non-anchored lines" do
      lines = ["SELINUX =disabled", "#SELINUX=disabled", " SELINUX=disabled", "SELINUXTYPE=targeted"]
      Krikri::PluginHelpers::SelinuxConfig.extract_value(lines, "SELINUX").must_be_nil
      Krikri::PluginHelpers::SelinuxConfig.extract_value(lines, "SELINUXTYPE").must_equal("targeted")
    end

    it "keeps quotes and strips only surrounding whitespace" do
      Krikri::PluginHelpers::SelinuxConfig.extract_value(["SELINUX=\"enforcing\""], "SELINUX").must_equal("\"enforcing\"")
      Krikri::PluginHelpers::SelinuxConfig.extract_value(["SELINUX= enforcing "], "SELINUX").must_equal("enforcing")
      Krikri::PluginHelpers::SelinuxConfig.extract_value(["SELINUX="], "SELINUX").must_equal("")
    end

    it "returns nil for a missing line (Python None)" do
      Krikri::PluginHelpers::SelinuxConfig.extract_value([] of String, "SELINUX").must_be_nil
      Krikri::PluginHelpers::SelinuxConfig.python_none(nil).must_equal("None")
      Krikri::PluginHelpers::SelinuxConfig.python_none("x").must_equal("x")
    end
  end

  describe ".policy_exists_error" do
    it "rejects a policy with no policy store under /etc/selinux" do
      Krikri::PluginHelpers::SelinuxConfig.policy_exists_error("krikri_policy")
        .must_equal("Policy krikri_policy does not exist in /etc/selinux/")
    end
  end
end
