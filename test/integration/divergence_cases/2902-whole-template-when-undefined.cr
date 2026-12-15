describe "divergence corpus" do
  it "replays 2902-whole-template-when-undefined" do
    expected, actual, report, expected_rc, actual_rc = divergence_transcripts_and_exit(2902, "whole-template-when-undefined")
    assert_equal(expected, actual, report)
    # The divergence is an error that fails the task on both engines; only
    # the blamed name (and so the byte count) differed.
    assert_equal(expected_rc, actual_rc) unless expected_rc.nil?
  end
end
