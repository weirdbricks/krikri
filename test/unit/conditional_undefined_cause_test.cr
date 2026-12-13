require "../minitest_helper"
require "../../src/krikri/conditional_undefined_cause"

# The shortened middle link and the bare missing-name record ansible prints
# when a conditional only meets the missing name INSIDE a value (issue #2417).
# Both conditional emitters - the when:/until: chain and assert's that: chain
# - build that shape through this one module, so its own gate is pinned here:
# a name the condition's own source spells out is a direct reference and
# keeps ansible's two-record block.
describe Krikri::ConditionalUndefinedCause do
  it "shortens the middle link to the bare period form" do
    Krikri::ConditionalUndefinedCause::BARE_MIDDLE.must_equal("Error while evaluating conditional.")
  end

  it "names the bare missing-name record" do
    Krikri::ConditionalUndefinedCause.record("nextcloud").must_equal("'nextcloud' is undefined")
  end

  it "reports the missing name a value-only reference hides" do
    Krikri::ConditionalUndefinedCause.missing_name(
      "Error while evaluating conditional: 'nextcloud' is undefined",
      "NC_CONFIG.hostnames | length > 0").must_equal("nextcloud")
  end

  it "keeps a direct reference's two-record block" do
    Krikri::ConditionalUndefinedCause.missing_name(
      "Error while evaluating conditional: 'nodejs_version' is undefined",
      "nodejs_version == _nodejs_version_short").must_be_nil
  end

  it "ignores a failure that is not this wording" do
    Krikri::ConditionalUndefinedCause.missing_name(
      "Error while evaluating conditional: object of type 'dict' has no attribute 'x'",
      "cfg.hostnames").must_be_nil
  end
end
