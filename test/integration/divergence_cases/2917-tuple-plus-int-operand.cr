describe "divergence corpus" do
  it "replays 2917-tuple-plus-int-operand" do
    expected, actual, report, expected_rc, actual_rc = divergence_transcripts_and_exit(2917, "tuple-plus-int-operand")
    assert_equal(expected, actual, report)
    assert_equal(expected_rc, actual_rc) unless expected_rc.nil?
  end
end
