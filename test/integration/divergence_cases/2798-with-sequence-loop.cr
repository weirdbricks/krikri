describe "divergence corpus" do
  it "replays 2798-with-sequence-loop" do
    expected, actual, report, expected_rc, actual_rc = divergence_transcripts_and_exit(2798, "with-sequence-loop")
    assert_equal(expected, actual, report)
    # The uncaught backwards range aborts the play, so which tasks ran and
    # the process status are part of the case; the capture recorded rc=2.
    assert_equal(expected_rc, actual_rc) unless expected_rc.nil?
  end
end
