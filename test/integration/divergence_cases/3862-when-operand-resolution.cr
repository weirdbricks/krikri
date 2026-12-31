describe "divergence corpus" do
  it "replays 3862-when-operand-resolution" do
    expected, actual, report, expected_rc, actual_rc = divergence_transcripts_and_exit(3862, "when-operand-resolution")
    assert_equal(expected, actual, report)
    # The case pins real's rc=0 once both ignored failures are absorbed; the
    # transcript above carries the per-task failure wording.
    assert_equal(expected_rc, actual_rc) unless expected_rc.nil?
  end
end
