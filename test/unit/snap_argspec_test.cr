require "../minitest_helper"
require "../../src/krikri/argspec_validator"

# community.general.snap's entry in data/argspecs.json - the table captured
# from the pinned community.general 12.5.0 snapshot (scripts/gen_argspecs.py).
# Issue #2641: the entry vanished with the port removal in 812997cb6 and did
# not come back with plugins/snap.cr in 2c2cef037, so every snap task reached
# the plugin with its arguments unvalidated: an unsupported parameter was
# silently ignored and a wrong-typed boolean read as false, where real ansible
# fails both at argument-spec validation before it looks for the snap binary.
# The corpus case 2641-snap-unsupported-parameter replays the same typo'd
# tasks end to end; this pins the table entry the failure comes from.
describe "community.general.snap argument spec" do
  it "carries the module's own six options" do
    entry = Krikri::ArgspecValidator.entry("community.general.snap")
    entry.try(&.as_h).try(&.["options"].as_h).try(&.keys.sort!).must_equal(
      %w[channel classic dangerous name options state])
  end

  it "rejects an unsupported parameter with the written spelling in the name" do
    failure = Krikri::ArgspecValidator.validate(
      "community.general.snap", "community.general.snap",
      {"name" => "core20", "channel" => "pbnnaf", "clasisc" => "false"},
      {"ansible_connection" => JSON::Any.new("local")})
    failure.wont_be_nil
    failure.as(Krikri::ArgspecValidator::Failure).msg.must_equal(
      "Unsupported parameters for (community.general.snap) module: clasisc. " \
      "Supported parameters include: channel, classic, dangerous, name, options, state.")
  end

  it "rejects a wrong-typed boolean dangerous" do
    failure = Krikri::ArgspecValidator.validate(
      "community.general.snap", "community.general.snap",
      {"name" => "core20", "dangerous" => "zovlmt"},
      {"ansible_connection" => JSON::Any.new("local")})
    failure.wont_be_nil
    # convert_bool.py's BOOLEANS is a frozenset, so the list real prints is
    # reordered per module process (PYTHONHASHSEED); krikri keeps one of its
    # orders. Only the wrapper and the membership can be pinned.
    msg = failure.as(Krikri::ArgspecValidator::Failure).msg
    msg.starts_with?(
      "argument 'dangerous' is of type str and we were unable to convert to bool: " \
      "The value 'zovlmt' is not a valid boolean. Valid booleans include: ").must_equal(true)
    msg.includes?("'yes'").must_equal(true)
    msg.includes?("'off'").must_equal(true)
  end
end
